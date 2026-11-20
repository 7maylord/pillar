// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {PillarHook} from "./PillarHook.sol";
import {MandateTerms, IServiceEscrowBinding} from "./interfaces/IPillar.sol";
import {Policy} from "./libraries/Policy.sol";
import {PositionRegistry} from "./libraries/PositionRegistry.sol";
import {ServiceAccounting} from "./libraries/ServiceAccounting.sol";

contract PillarVault is IUnlockCallback, EIP712 {
    using SafeERC20 for IERC20;
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    enum Operation {
        Add,
        Collect,
        Unwind,
        Rebalance
    }

    enum RebalanceStatus {
        Ready,
        Unbound,
        Busy,
        CoreUnlocked,
        NotActive,
        Expired,
        Cooldown
    }

    struct Target {
        int24 lower;
        int24 upper;
        uint128 liquidity;
    }

    struct RebalancePlan {
        uint256 nonce;
        uint64 deadline;
        int24 expectedTick;
        uint24 maxTickDrift;
        Target[] targets;
        uint256 maxAmount0;
        uint256 maxAmount1;
        uint256 minIdle0;
        uint256 minIdle1;
    }

    uint24 private constant BPS = 10_000;
    uint64 private constant MIN_TIMELOCK = 1 hours;
    uint64 private constant MAX_TIMELOCK = 30 days;
    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant REBALANCE_TYPEHASH = keccak256(
        "RebalancePlan(uint256 nonce,uint64 deadline,int24 expectedTick,uint24 maxTickDrift,Target[] targets,uint256 maxAmount0,uint256 maxAmount1,uint256 minIdle0,uint256 minIdle1)Target(int24 lower,int24 upper,uint128 liquidity)"
    );
    bytes32 private constant TARGET_TYPEHASH = keccak256("Target(int24 lower,int24 upper,uint128 liquidity)");

    Policy.Config private _policy;
    Policy.Config private _pendingPolicy;
    uint64 public updateExecutableAt;
    bool public migrationOptedOut;
    uint128 public immutable maxPositionLiquidity;
    bytes32 public policyHash;
    address public operator;
    uint256 public operationNonce;
    uint256 public lastRebalanceAt;
    uint64 public rebalanceCount;

    IPoolManager public immutable poolManager;
    PillarHook public immutable hook;
    address public immutable manager;
    address public immutable bootstrapper;
    address public escrow;
    bool public operationInProgress;
    bytes32 private pendingOperation;
    PoolKey private key;

    error Unauthorized();
    error InvalidBinding();
    error AlreadyBound();
    error OperationInProgress();
    error PoolManagerUnlocked();
    error InvalidCallback();
    error CapitalLocked();
    error SetupClosed();
    error InvalidLiquidity();
    error NeedsInventory(address token, uint256 available, uint256 required);
    error UnsupportedTransfer();
    error UnsettledDelta();
    error RebalanceUnavailable(RebalanceStatus status);
    error InvalidNonce();
    error InvalidDeadline();
    error TickDrift();
    error InvalidTargets();
    error CenterShift();
    error ContributionExceeded();
    error IdleBalanceTooLow();
    error UnqualifiedRepair();
    error InvalidPolicyVersion();
    error InvalidDelay();
    error UpdatePending();
    error NoUpdatePending();
    error NoExecutableUpdate();
    error UpdateOptedOut();

    event Bound(address indexed escrow);
    event Deposited(uint256 amount0, uint256 amount1);
    event Withdrawn(uint256 amount0, uint256 amount1);
    event OperationCompleted(Operation operation, int256 delta0, int256 delta1);
    event FeesCollected(uint256 amount0, uint256 amount1);
    event OperatorChanged(address indexed operator, uint256 nonce);
    event Rebalanced(uint256 indexed nonce, address indexed caller, int24 tick, uint256 idle0, uint256 idle1);
    event PolicyUpdateScheduled(uint32 indexed version, uint64 executableAt, bytes32 indexed policyHash);
    event PolicyUpdateOptedOut(uint64 executableAt);
    event PolicyUpdateCancelled();
    event PolicyUpdated(bytes32 indexed oldHash, bytes32 indexed newHash, uint32 indexed version);

    constructor(
        IPoolManager poolManager_,
        PillarHook hook_,
        address manager_,
        address bootstrapper_,
        Policy.Config memory policy_
    ) EIP712("PillarVault", Strings.toString(policy_.version)) {
        if (
            address(poolManager_).code.length == 0 || address(hook_).code.length == 0 || manager_ == address(0)
                || bootstrapper_ == address(0) || address(hook_.poolManager()) != address(poolManager_)
        ) revert InvalidBinding();
        poolManager = poolManager_;
        hook = hook_;
        manager = manager_;
        bootstrapper = bootstrapper_;
        PillarHook.Config memory config = hook_.getConfig();
        if (config.tickSpacing != 60) revert InvalidBinding();
        key = PoolKey(config.currency0, config.currency1, config.fee, config.tickSpacing, IHooks(address(hook_)));
        maxPositionLiquidity = Pool.tickSpacingToMaxLiquidityPerTick(config.tickSpacing);
        Policy.validate(policy_);
        if (PoolId.unwrap(policy_.approvedPool) != PoolId.unwrap(key.toId())) revert InvalidBinding();
        _policy = policy_;
        policyHash = Policy.digest(policy_, maxPositionLiquidity, config.tickSpacing);
    }

    /// @notice Active rebalance policy, including its version and approved pool.
    function activePolicy() external view returns (Policy.Config memory) {
        return _policy;
    }

    /// @notice Version of the active policy, used in signed-intent domains and records.
    function policyVersion() external view returns (uint32) {
        return _policy.version;
    }

    /// @notice Policy awaiting timelocked activation, if any.
    function pendingPolicy() external view returns (Policy.Config memory) {
        return _pendingPolicy;
    }

    /// @notice Schedule a versioned policy upgrade. The manager may opt out before execution.
    function schedulePolicyUpdate(Policy.Config calldata next, uint64 delay) external onlyManager idleOperation {
        Policy.validate(next);
        if (next.version != _policy.version + 1) revert InvalidPolicyVersion();
        if (PoolId.unwrap(next.approvedPool) != PoolId.unwrap(key.toId())) revert InvalidBinding();
        if (delay < MIN_TIMELOCK || delay > MAX_TIMELOCK) revert InvalidDelay();
        if (updateExecutableAt != 0) revert UpdatePending();
        _pendingPolicy = next;
        updateExecutableAt = uint64(block.timestamp) + delay;
        migrationOptedOut = false;
        emit PolicyUpdateScheduled(
            next.version, updateExecutableAt, Policy.digest(next, maxPositionLiquidity, key.tickSpacing)
        );
    }

    /// @notice Manager withdrawal right during a pending migration.
    function optOutOfPolicyUpdate() external onlyManager {
        if (updateExecutableAt == 0) revert NoUpdatePending();
        migrationOptedOut = true;
        emit PolicyUpdateOptedOut(updateExecutableAt);
    }

    function cancelPolicyUpdate() external onlyManager {
        if (updateExecutableAt == 0) revert NoUpdatePending();
        _clearPending();
        emit PolicyUpdateCancelled();
    }

    /// @notice Permissionless activation after the timelock, unless the manager opted out.
    function executePolicyUpdate() external {
        if (updateExecutableAt == 0 || block.timestamp < updateExecutableAt) revert NoExecutableUpdate();
        if (migrationOptedOut) revert UpdateOptedOut();
        Policy.Config memory next = _pendingPolicy;
        bytes32 oldHash = policyHash;
        _policy = next;
        policyHash = Policy.digest(next, maxPositionLiquidity, key.tickSpacing);
        _clearPending();
        emit PolicyUpdated(oldHash, policyHash, next.version);
    }

    function _clearPending() private {
        delete _pendingPolicy;
        updateExecutableAt = 0;
        migrationOptedOut = false;
    }

    /// @dev The EIP-712 version follows the active policy, so migration invalidates old signatures.
    function _hashTypedDataV4(bytes32 structHash) internal view override returns (bytes32) {
        bytes32 domain = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH,
                keccak256("PillarVault"),
                keccak256(bytes(Strings.toString(_policy.version))),
                block.chainid,
                address(this)
            )
        );
        return MessageHashUtils.toTypedDataHash(domain, structHash);
    }

    function eip712Domain()
        public
        view
        override
        returns (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        )
    {
        return (
            hex"0f",
            "PillarVault",
            Strings.toString(_policy.version),
            block.chainid,
            address(this),
            bytes32(0),
            new uint256[](0)
        );
    }

    modifier onlyManager() {
        if (msg.sender != manager) revert Unauthorized();
        _;
    }

    modifier onlyManagerOrOperator() {
        if (msg.sender != manager && (operator == address(0) || msg.sender != operator)) revert Unauthorized();
        _;
    }

    // Also guards ERC-20 transfers, so their callbacks cannot change the service lifecycle.
    modifier idleOperation() {
        if (operationInProgress) revert OperationInProgress();
        if (poolManager.isUnlocked()) revert PoolManagerUnlocked();
        if (escrow == address(0) || hook.vault() != address(this) || hook.escrow() != escrow) revert InvalidBinding();
        operationInProgress = true;
        _;
        operationInProgress = false;
    }

    function bindEscrow(address escrow_) external {
        if (msg.sender != bootstrapper) revert Unauthorized();
        if (escrow != address(0)) revert AlreadyBound();
        if (escrow_.code.length == 0 || hook.vault() != address(this) || hook.escrow() != escrow_) {
            revert InvalidBinding();
        }
        IServiceEscrowBinding candidate = IServiceEscrowBinding(escrow_);
        MandateTerms memory terms = candidate.getTerms();
        if (
            candidate.hook() != address(hook) || candidate.vault() != address(this) || terms.manager != manager
                || PoolId.unwrap(terms.poolId) != PoolId.unwrap(key.toId()) || candidate.termsHash() != hook.termsHash()
                || candidate.termsHash() != keccak256(abi.encode(block.chainid, terms, address(hook), address(this)))
        ) revert InvalidBinding();
        escrow = escrow_;
        emit Bound(escrow_);
    }

    function deposit(uint256 amount0, uint256 amount1) external onlyManager idleOperation {
        _deposit(key.currency0, amount0);
        _deposit(key.currency1, amount1);
        emit Deposited(amount0, amount1);
    }

    /// @notice Establish positions before activation. Active management uses the bounded repair plan (M4).
    function addLiquidity(int24 lower, int24 upper, uint128 liquidity) external onlyManager idleOperation {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (clock.started || clock.isSealed) revert SetupClosed();
        if (liquidity == 0 || liquidity > uint128(type(int128).max)) revert InvalidLiquidity();
        _unlock(
            Operation.Add,
            ModifyLiquidityParams(lower, upper, int256(uint256(liquidity)), PositionRegistry.saltFor(lower, upper))
        );
    }

    function collectFees() external onlyManagerOrOperator idleOperation {
        _unlock(Operation.Collect, ModifyLiquidityParams(0, 0, 0, bytes32(0)));
    }

    function setOperator(address operator_) external onlyManager idleOperation {
        operator = operator_;
        // Rotation invalidates prepared plans, including if the old address returns.
        ++operationNonce;
        emit OperatorChanged(operator_, operationNonce);
    }

    function canRebalance() public view returns (RebalanceStatus status, uint256 nonce, uint256 nextAllowedAt) {
        nonce = operationNonce;
        nextAllowedAt = lastRebalanceAt == 0 ? 0 : lastRebalanceAt + _policy.cooldown;
        if (escrow == address(0)) return (RebalanceStatus.Unbound, nonce, nextAllowedAt);
        if (operationInProgress) return (RebalanceStatus.Busy, nonce, nextAllowedAt);
        if (poolManager.isUnlocked()) return (RebalanceStatus.CoreUnlocked, nonce, nextAllowedAt);
        return (_serviceStatus(nextAllowedAt), nonce, nextAllowedAt);
    }

    function _serviceStatus(uint256 nextAllowedAt) private view returns (RebalanceStatus) {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (!clock.started || clock.isSealed) return RebalanceStatus.NotActive;
        if (block.timestamp >= clock.endTime) return RebalanceStatus.Expired;
        if (block.timestamp < nextAllowedAt) return RebalanceStatus.Cooldown;
        return RebalanceStatus.Ready;
    }

    /// @notice EIP-712 digest a manager signs to authorize a rebalance.
    function rebalancePlanDigest(RebalancePlan calldata plan) public view returns (bytes32) {
        bytes32[] memory targetHashes = new bytes32[](plan.targets.length);
        for (uint256 i; i < plan.targets.length; ++i) {
            targetHashes[i] = keccak256(
                abi.encode(TARGET_TYPEHASH, plan.targets[i].lower, plan.targets[i].upper, plan.targets[i].liquidity)
            );
        }
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    REBALANCE_TYPEHASH,
                    plan.nonce,
                    plan.deadline,
                    plan.expectedTick,
                    plan.maxTickDrift,
                    keccak256(abi.encodePacked(targetHashes)),
                    plan.maxAmount0,
                    plan.maxAmount1,
                    plan.minIdle0,
                    plan.minIdle1
                )
            )
        );
    }

    /// @notice Permissionless delivery of a manager-signed rebalance intent.
    function rebalanceWithSignature(RebalancePlan calldata plan, bytes calldata signature) external idleOperation {
        if (!SignatureChecker.isValidSignatureNow(manager, rebalancePlanDigest(plan), signature)) {
            revert Unauthorized();
        }
        _rebalance(plan);
    }

    function rebalance(RebalancePlan calldata plan) external onlyManagerOrOperator idleOperation {
        _rebalance(plan);
    }

    function _rebalance(RebalancePlan calldata plan) internal {
        RebalanceStatus status = _serviceStatus(lastRebalanceAt == 0 ? 0 : lastRebalanceAt + _policy.cooldown);
        if (status != RebalanceStatus.Ready) revert RebalanceUnavailable(status);
        if (plan.nonce != operationNonce) revert InvalidNonce();
        if (plan.deadline < block.timestamp || plan.deadline - block.timestamp > _policy.maxPlanLifetime) {
            revert InvalidDeadline();
        }
        (, int24 tick,,) = poolManager.getSlot0(key.toId());
        if (
            plan.expectedTick < TickMath.MIN_TICK || plan.expectedTick > TickMath.MAX_TICK
                || plan.maxTickDrift > _policy.maxTickDrift
                || _abs(int256(tick) - plan.expectedTick) > plan.maxTickDrift
        ) revert TickDrift();
        _validateTargets(plan.targets, tick);
        uint256 before0 = IERC20(Currency.unwrap(key.currency0)).balanceOf(address(this));
        uint256 before1 = IERC20(Currency.unwrap(key.currency1)).balanceOf(address(this));
        _execute(abi.encode(Operation.Rebalance, abi.encode(plan)));
        uint256 after0 = IERC20(Currency.unwrap(key.currency0)).balanceOf(address(this));
        uint256 after1 = IERC20(Currency.unwrap(key.currency1)).balanceOf(address(this));
        if (
            (before0 > after0 && before0 - after0 > plan.maxAmount0)
                || (before1 > after1 && before1 - after1 > plan.maxAmount1)
        ) {
            revert ContributionExceeded();
        }
        // Policy ceiling on capital contributed in one rebalance, independent of
        // the plan's own (potentially unlimited) maxAmount fields.
        _checkFraction(before0, after0, before1, after1);
        if (after0 < plan.minIdle0 || after1 < plan.minIdle1) revert IdleBalanceTooLow();
        (,, bool qualified, bool measurementActive) = hook.getDepth();
        if (!qualified || !measurementActive) revert UnqualifiedRepair();
        uint256 completedNonce = operationNonce++;
        ++rebalanceCount;
        lastRebalanceAt = block.timestamp;
        emit Rebalanced(completedNonce, msg.sender, tick, after0, after1);
    }

    function _validateTargets(Target[] calldata targets, int24 tick) internal view {
        if (targets.length == 0 || targets.length > 3) revert InvalidTargets();
        PositionRegistry.Position[3] memory positions = hook.getPositions();
        int256 previousCenterTwice;
        bool found;
        for (uint256 i; i < 3; ++i) {
            if (positions[i].range.liquidity != 0) {
                previousCenterTwice = int256(positions[i].tickLower) + positions[i].tickUpper;
                found = true;
                break;
            }
        }
        if (!found) revert InvalidTargets();
        int256 spacing = key.tickSpacing;
        int256 aligned = int256(tick) / spacing;
        if (tick < 0 && int256(tick) % spacing != 0) --aligned;
        aligned *= spacing;
        for (uint256 i; i < targets.length; ++i) {
            Target calldata target = targets[i];
            int256 width = int256(target.upper) - target.lower;
            if (
                target.lower < TickMath.MIN_TICK || target.upper > TickMath.MAX_TICK || target.lower % spacing != 0
                    || target.upper % spacing != 0 || width < int256(uint256(_policy.minWidth))
                    || width > int256(uint256(_policy.maxWidth)) || target.liquidity == 0
                    || target.liquidity > maxPositionLiquidity
            ) revert InvalidTargets();
            for (uint256 j; j < i; ++j) {
                if (target.lower == targets[j].lower && target.upper == targets[j].upper) revert InvalidTargets();
            }
            int256 centerTwice = int256(target.lower) + target.upper;
            if (_abs(centerTwice - previousCenterTwice) > uint256(_policy.maxCenterShift) * 2) revert CenterShift();
            if (i == 0) {
                if (width % (2 * spacing) != 0) revert InvalidTargets();
                int256 minCenter = int256(TickMath.minUsableTick(key.tickSpacing)) + width / 2;
                int256 maxCenter = int256(TickMath.maxUsableTick(key.tickSpacing)) - width / 2;
                if (aligned < minCenter) aligned = minCenter;
                if (aligned > maxCenter) aligned = maxCenter;
                if (centerTwice != aligned * 2) revert InvalidTargets();
            }
        }
    }

    function _checkFraction(uint256 before0, uint256 after0, uint256 before1, uint256 after1) internal view {
        if (
            (before0 > after0 && before0 - after0 > Math.mulDiv(before0, _policy.maxFractionMoved, BPS))
                || (before1 > after1 && before1 - after1 > Math.mulDiv(before1, _policy.maxFractionMoved, BPS))
        ) revert ContributionExceeded();
    }

    function _abs(int256 value) private pure returns (uint256) {
        return uint256(value < 0 ? -value : value);
    }

    function unwind() external onlyManager idleOperation {
        _requireCapitalUnlocked();
        _unlock(Operation.Unwind, ModifyLiquidityParams(0, 0, 0, bytes32(0)));
    }

    function withdraw(uint256 amount0, uint256 amount1) external onlyManager idleOperation {
        _requireCapitalUnlocked();
        _transferExact(IERC20(Currency.unwrap(key.currency0)), manager, amount0);
        _transferExact(IERC20(Currency.unwrap(key.currency1)), manager, amount1);
        emit Withdrawn(amount0, amount1);
    }

    function _requireCapitalUnlocked() private view {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (clock.started && !clock.isSealed) revert CapitalLocked();
    }

    function _unlock(Operation operation, ModifyLiquidityParams memory params) private {
        _execute(abi.encode(operation, abi.encode(params)));
    }

    function _execute(bytes memory data) private {
        pendingOperation = keccak256(data);
        poolManager.unlock(data);
        if (pendingOperation != bytes32(0) || poolManager.isUnlocked()) revert InvalidCallback();
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (
            msg.sender != address(poolManager) || !operationInProgress || pendingOperation == bytes32(0)
                || pendingOperation != keccak256(data) || !poolManager.isUnlocked()
        ) revert InvalidCallback();
        // Consume before external calls so the expected callback cannot be replayed or nested.
        pendingOperation = bytes32(0);
        (Operation operation, bytes memory payload) = abi.decode(data, (Operation, bytes));
        uint256 fees0;
        uint256 fees1;
        if (operation == Operation.Add) {
            poolManager.modifyLiquidity(key, abi.decode(payload, (ModifyLiquidityParams)), "");
        } else {
            PositionRegistry.Position[3] memory positions = hook.getPositions();
            for (uint256 i; i < 3; ++i) {
                PositionRegistry.Position memory position = positions[i];
                if (position.range.liquidity == 0) continue;
                ModifyLiquidityParams memory params = ModifyLiquidityParams(
                    position.tickLower,
                    position.tickUpper,
                    operation == Operation.Collect ? int256(0) : -int256(uint256(position.range.liquidity)),
                    PositionRegistry.saltFor(position.tickLower, position.tickUpper)
                );
                (, BalanceDelta fees) = poolManager.modifyLiquidity(key, params, "");
                // Fees are already included in the caller's net delta; these values are reporting only.
                fees0 += uint128(fees.amount0());
                fees1 += uint128(fees.amount1());
            }
        }
        if (operation == Operation.Rebalance) {
            RebalancePlan memory plan = abi.decode(payload, (RebalancePlan));
            for (uint256 i; i < plan.targets.length; ++i) {
                Target memory target = plan.targets[i];
                poolManager.modifyLiquidity(
                    key,
                    ModifyLiquidityParams(
                        target.lower,
                        target.upper,
                        int256(uint256(target.liquidity)),
                        PositionRegistry.saltFor(target.lower, target.upper)
                    ),
                    ""
                );
            }
        }
        int256 delta0 = poolManager.currencyDelta(address(this), key.currency0);
        int256 delta1 = poolManager.currencyDelta(address(this), key.currency1);
        _settle(key.currency0, delta0);
        _settle(key.currency1, delta1);
        if (
            poolManager.currencyDelta(address(this), key.currency0) != 0
                || poolManager.currencyDelta(address(this), key.currency1) != 0
        ) revert UnsettledDelta();
        emit OperationCompleted(operation, delta0, delta1);
        if (operation == Operation.Collect) emit FeesCollected(fees0, fees1);
        return "";
    }

    function _deposit(Currency currency, uint256 amount) private {
        if (amount == 0) return;
        IERC20 token = IERC20(Currency.unwrap(currency));
        uint256 beforeBalance = token.balanceOf(address(this));
        uint256 beforeManager = token.balanceOf(manager);
        token.safeTransferFrom(manager, address(this), amount);
        if (
            token.balanceOf(address(this)) != beforeBalance + amount
                || token.balanceOf(manager) != beforeManager - amount
        ) {
            revert UnsupportedTransfer();
        }
    }

    function _transferExact(IERC20 token, address recipient, uint256 amount) private {
        if (amount == 0) return;
        uint256 beforeBalance = token.balanceOf(address(this));
        if (beforeBalance < amount) revert NeedsInventory(address(token), beforeBalance, amount);
        uint256 beforeRecipient = token.balanceOf(recipient);
        token.safeTransfer(recipient, amount);
        if (
            token.balanceOf(address(this)) != beforeBalance - amount
                || token.balanceOf(recipient) != beforeRecipient + amount
        ) {
            revert UnsupportedTransfer();
        }
    }

    function _settle(Currency currency, int256 delta) private {
        IERC20 token = IERC20(Currency.unwrap(currency));
        if (delta < 0) {
            uint256 amount = uint256(-delta);
            poolManager.sync(currency);
            _transferExact(token, address(poolManager), amount);
            if (poolManager.settle() != amount) revert UnsupportedTransfer();
        } else if (delta > 0) {
            uint256 amount = uint256(delta);
            uint256 beforeBalance = token.balanceOf(address(this));
            uint256 beforeManager = token.balanceOf(address(poolManager));
            poolManager.take(currency, address(this), amount);
            if (
                token.balanceOf(address(this)) != beforeBalance + amount
                    || token.balanceOf(address(poolManager)) != beforeManager - amount
            ) {
                revert UnsupportedTransfer();
            }
        }
    }
}
