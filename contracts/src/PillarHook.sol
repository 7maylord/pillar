// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {DepthMath} from "./libraries/DepthMath.sol";
import {PositionRegistry} from "./libraries/PositionRegistry.sol";
import {ServiceAccounting} from "./libraries/ServiceAccounting.sol";
import {MandateTerms, IServiceEscrowBinding, IPillarVaultState} from "./interfaces/IPillar.sol";

contract PillarHook is BaseHook {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;
    using PositionRegistry for PositionRegistry.State;
    using ServiceAccounting for ServiceAccounting.Clock;

    struct Config {
        Currency currency0;
        Currency currency1;
        uint24 fee;
        int24 tickSpacing;
        uint160 initialSqrtPriceX96;
        uint128 target0NetInput;
        uint128 target1NetInput;
        uint16 maxPriceMoveBps;
        uint64 durationSeconds;
    }

    bytes32 public constant metricVersion = keccak256("POOL_RELATIVE_NET_INPUT_V1");
    address public immutable bootstrapper;
    PoolId public immutable poolId;
    uint160 public immutable lowerMultiplier;
    uint160 public immutable upperMultiplier;
    // Configuration is written only in construction; bindings only in bind(). No upgrade or editing path exists.
    Config private config;
    address public vault;
    address public escrow;
    bytes32 public termsHash;
    bool public initialized;
    PositionRegistry.State private registry;
    ServiceAccounting.Clock private clock;
    uint256 private capacity0;
    uint256 private capacity1;

    error InvalidConfiguration();
    error Unauthorized();
    error InvalidPoolId();
    error InvalidBinding();
    error AlreadyBound();
    error NotInitialized();
    error PoolManagerUnlocked();
    error VaultOperationInProgress();
    error Unqualified();

    event ServiceStateChanged(
        uint256 effectiveTimestamp, bool qualified, uint256 capacity0, uint256 capacity1, uint64 qualifiedSeconds
    );
    event Checkpointed(uint64 timestamp, uint64 qualifiedSeconds);
    event Bound(address indexed vault, address indexed escrow, bytes32 termsHash);

    constructor(IPoolManager manager_, address bootstrapper_, Config memory config_) BaseHook(manager_) {
        if (
            address(manager_).code.length == 0 || bootstrapper_ == address(0)
                || Currency.unwrap(config_.currency0) == address(0)
                || Currency.unwrap(config_.currency0) >= Currency.unwrap(config_.currency1)
                || Currency.unwrap(config_.currency0).code.length == 0
                || Currency.unwrap(config_.currency1).code.length == 0 || config_.fee > 1_000_000
                || config_.tickSpacing < TickMath.MIN_TICK_SPACING || config_.tickSpacing > TickMath.MAX_TICK_SPACING
                || config_.initialSqrtPriceX96 < TickMath.MIN_SQRT_PRICE
                || config_.initialSqrtPriceX96 >= TickMath.MAX_SQRT_PRICE || config_.target0NetInput == 0
                || config_.target1NetInput == 0 || config_.durationSeconds < 60 || config_.durationSeconds > 2_592_000
        ) revert InvalidConfiguration();
        DepthMath.Multipliers memory ratio = DepthMath.multipliers(config_.maxPriceMoveBps);
        lowerMultiplier = ratio.lower;
        upperMultiplier = ratio.upper;
        bootstrapper = bootstrapper_;
        config = config_;
        poolId = PoolKey(config_.currency0, config_.currency1, config_.fee, config_.tickSpacing, IHooks(address(this)))
            .toId();
    }

    function getConfig() external view returns (Config memory) {
        return config;
    }

    function bind(address vault_, address escrow_) external {
        if (msg.sender != bootstrapper) revert Unauthorized();
        if (vault != address(0)) revert AlreadyBound();
        if (vault_.code.length == 0 || escrow_.code.length == 0) revert InvalidBinding();
        IServiceEscrowBinding candidate = IServiceEscrowBinding(escrow_);
        MandateTerms memory terms = candidate.getTerms();
        IPillarVaultState capital = IPillarVaultState(vault_);
        bytes32 hash = keccak256(abi.encode(block.chainid, terms, address(this), vault_));
        if (
            candidate.hook() != address(this) || candidate.vault() != vault_ || candidate.termsHash() != hash
                || capital.hook() != address(this) || capital.poolManager() != address(poolManager)
                || capital.manager() != terms.manager || PoolId.unwrap(terms.poolId) != PoolId.unwrap(poolId)
                || terms.metricVersion != metricVersion || terms.target0NetInput != config.target0NetInput
                || terms.target1NetInput != config.target1NetInput || terms.maxPriceMoveBps != config.maxPriceMoveBps
                || terms.durationSeconds != config.durationSeconds
        ) revert InvalidBinding();
        vault = vault_;
        escrow = escrow_;
        termsHash = hash;
        emit Bound(vault_, escrow_, hash);
    }

    function assertIdle() public view {
        if (vault == address(0)) revert InvalidBinding();
        if (poolManager.isUnlocked()) revert PoolManagerUnlocked();
        if (IPillarVaultState(vault).operationInProgress()) revert VaultOperationInProgress();
    }

    function start() external {
        if (msg.sender != escrow) revert Unauthorized();
        assertIdle();
        if (!initialized) revert NotInitialized();
        _refresh();
        if (!clock.currentlyQualified) revert Unqualified();
        clock.start(config.durationSeconds);
    }

    function seal() external returns (uint64) {
        if (msg.sender != escrow) revert Unauthorized();
        assertIdle();
        return clock.seal();
    }

    function checkpoint() external {
        assertIdle();
        clock.checkpoint();
        emit Checkpointed(clock.lastCheckpoint, clock.qualifiedSeconds);
    }

    function getClock() external view returns (ServiceAccounting.Clock memory, uint64 projectedSeconds) {
        return (clock, clock.preview());
    }

    function getDepth() external view returns (uint256, uint256, bool qualified, bool measurementActive) {
        return (capacity0, capacity1, clock.currentlyQualified, initialized && !clock.isSealed);
    }

    function previewCurrentDepth() public view returns (DepthMath.Depth memory) {
        if (!initialized) revert NotInitialized();
        (uint160 price,,,) = poolManager.getSlot0(poolId);
        return DepthMath.measure(price, DepthMath.Multipliers(lowerMultiplier, upperMultiplier), registry.ranges());
    }

    function getPositions() external view returns (PositionRegistry.Position[3] memory) {
        return registry.positions;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory p) {
        p.beforeInitialize = true;
        p.beforeAddLiquidity = true;
        p.afterAddLiquidity = true;
        p.beforeRemoveLiquidity = true;
        p.afterRemoveLiquidity = true;
        p.beforeSwap = true;
        p.afterSwap = true;
    }

    function _authenticate(PoolKey calldata key) private view {
        if (PoolId.unwrap(key.toId()) != PoolId.unwrap(poolId)) revert InvalidPoolId();
    }

    function _refresh() private {
        if (clock.isSealed) return;
        DepthMath.Depth memory depth = previewCurrentDepth();
        capacity0 = depth.capacity0;
        capacity1 = depth.capacity1;
        bool qualified = capacity0 >= config.target0NetInput && capacity1 >= config.target1NetInput;
        if (qualified != clock.currentlyQualified) {
            clock.currentlyQualified = qualified;
            emit ServiceStateChanged(block.timestamp, qualified, capacity0, capacity1, clock.qualifiedSeconds);
        }
    }

    function _beforeInitialize(address sender, PoolKey calldata key, uint160 price) internal override returns (bytes4) {
        _authenticate(key);
        if (vault == address(0) || IPillarVaultState(vault).escrow() != escrow) revert InvalidBinding();
        if (sender != bootstrapper) revert Unauthorized();
        if (price != config.initialSqrtPriceX96) revert InvalidConfiguration();
        initialized = true;
        return IHooks.beforeInitialize.selector;
    }

    function _beforeLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata params) private {
        _authenticate(key);
        if (sender != vault || vault == address(0)) revert Unauthorized();
        registry.validate(params, key.tickSpacing);
        clock.checkpoint();
    }

    function _afterLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata params) private {
        _authenticate(key);
        if (sender != vault || vault == address(0)) revert Unauthorized();
        registry.refresh(poolManager, poolId, vault, params);
        _refresh();
    }

    function _beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) internal override returns (bytes4) {
        _beforeLiquidity(sender, key, params);
        return IHooks.beforeAddLiquidity.selector;
    }

    function _beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata
    ) internal override returns (bytes4) {
        _beforeLiquidity(sender, key, params);
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function _afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        _afterLiquidity(sender, key, params);
        return (IHooks.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function _afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal override returns (bytes4, BalanceDelta) {
        _afterLiquidity(sender, key, params);
        return (IHooks.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function _beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _authenticate(key);
        clock.checkpoint();
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function _afterSwap(address, PoolKey calldata key, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        _authenticate(key);
        _refresh();
        return (IHooks.afterSwap.selector, 0);
    }
}
