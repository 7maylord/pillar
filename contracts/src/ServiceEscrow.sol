// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {CuratorRegistry} from "./CuratorRegistry.sol";
import {MandateTerms, IPillarHook, IPillarVaultState} from "./interfaces/IPillar.sol";
import {ServiceAccounting} from "./libraries/ServiceAccounting.sol";

contract ServiceEscrow is ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum State {
        Unfunded,
        Funded,
        Active,
        Cancelled,
        Settled,
        Terminated
    }
    uint256 private constant RECORD_GAS = 400_000;
    uint256 private constant RECORD_GAS_MARGIN = 50_000;
    address public immutable hook;
    address public immutable vault;
    address public immutable bootstrapper;
    bytes32 public immutable termsHash;
    // Assigned only in construction; no administrative setter or upgrade mechanism.
    MandateTerms private terms;
    State public state;
    bool public funded;
    uint256 public totalFinalized;
    uint256 public totalClaimed;
    mapping(address beneficiary => uint256 amount) public claimable;
    ServiceAccounting.Settlement private finalSettlement;
    CuratorRegistry public registry;
    address public followerRecipient;
    uint16 public followerBps;
    uint256 public finalFollowerPayment;

    error InvalidTerms();
    error InvalidBinding();
    error Unauthorized();
    error InvalidState();
    error DeadlineExceeded();
    error NotYetExpired();
    error AlreadyExpired();
    error UnsupportedTransfer();
    error Insolvent();
    error RegistryAlreadySet();
    error InvalidFollowerSplit();
    error InsufficientGas();

    event Funded(address indexed buyer, address indexed paymentToken, uint256 budget);
    event Activated(uint64 startTime, uint64 endTime, bytes32 metricVersion);
    event Finalized(
        State reason,
        uint64 qualifiedSeconds,
        uint256 grossEarned,
        uint256 platformFee,
        uint256 managerPayment,
        uint256 buyerRefund
    );
    event Claimed(address indexed beneficiary, uint256 amount);
    event ExcessRecovered(uint256 amount);
    event RegistryRecordFailed();

    constructor(MandateTerms memory terms_, address hook_, address vault_, address bootstrapper_) {
        if (
            terms_.buyer == address(0) || terms_.manager == address(0) || terms_.managerRecipient == address(0)
                || terms_.platformRecipient == address(0) || terms_.paymentToken.code.length == 0 || terms_.budget == 0
                || terms_.durationSeconds < 60 || terms_.durationSeconds > 2_592_000
                || terms_.activationDeadline <= block.timestamp || terms_.target0NetInput == 0
                || terms_.target1NetInput == 0 || terms_.maxPriceMoveBps == 0 || terms_.maxPriceMoveBps > 1000
                || terms_.platformFeeBps > 1000 || terms_.metricVersion != keccak256("POOL_RELATIVE_NET_INPUT_V1")
                || hook_.code.length == 0 || vault_.code.length == 0
        ) revert InvalidTerms();
        terms = terms_;
        hook = hook_;
        vault = vault_;
        bootstrapper = bootstrapper_;
        termsHash = keccak256(abi.encode(block.chainid, terms_, hook_, vault_));
    }

    function getTerms() external view returns (MandateTerms memory) {
        return terms;
    }

    /// @notice Route part of the manager's service payment to follower shares.
    function setFollowerRecipient(address recipient, uint16 bps) external {
        if (msg.sender != terms.manager && msg.sender != bootstrapper) revert Unauthorized();
        if (recipient == address(0) || bps > 1000 || followerRecipient != address(0) || state != State.Unfunded) {
            revert InvalidFollowerSplit();
        }
        followerRecipient = recipient;
        followerBps = bps;
    }

    /// @notice One-time binding of the manager's on-chain performance registry.
    function setRegistry(address registry_) external {
        if (msg.sender != terms.manager && msg.sender != bootstrapper) revert Unauthorized();
        if (registry_ == address(0) || address(registry) != address(0)) revert RegistryAlreadySet();
        registry = CuratorRegistry(registry_);
    }

    function isTerminal() public view returns (bool) {
        return state >= State.Cancelled;
    }

    function fund() external nonReentrant {
        if (msg.sender != terms.buyer) revert Unauthorized();
        if (state != State.Unfunded) revert InvalidState();
        if (block.timestamp >= terms.activationDeadline) revert DeadlineExceeded();
        // Funding an escrow that the hook cannot seal would strand a prepaid budget.
        if (
            IPillarHook(hook).escrow() != address(this) || IPillarHook(hook).vault() != vault
                || IPillarVaultState(vault).escrow() != address(this)
        ) revert InvalidBinding();
        IPillarHook(hook).assertIdle();
        IERC20 token = IERC20(terms.paymentToken);
        uint256 beforeBalance = token.balanceOf(address(this));
        uint256 beforeBuyer = token.balanceOf(msg.sender);
        token.safeTransferFrom(msg.sender, address(this), terms.budget);
        if (
            token.balanceOf(address(this)) != beforeBalance + terms.budget
                || token.balanceOf(msg.sender) != beforeBuyer - terms.budget
        ) revert UnsupportedTransfer();
        funded = true;
        state = State.Funded;
        emit Funded(msg.sender, terms.paymentToken, terms.budget);
    }

    function activate() external nonReentrant {
        if (msg.sender != terms.manager) revert Unauthorized();
        if (state != State.Funded) revert InvalidState();
        if (block.timestamp > terms.activationDeadline) revert DeadlineExceeded();
        IPillarHook(hook).start();
        state = State.Active;
        (ServiceAccounting.Clock memory clock,) = IPillarHook(hook).getClock();
        emit Activated(clock.startTime, clock.endTime, terms.metricVersion);
    }

    function cancelBeforeActivation() external nonReentrant {
        if (msg.sender != terms.buyer) revert Unauthorized();
        _cancel();
    }

    function expireUnactivated() external nonReentrant {
        if (block.timestamp <= terms.activationDeadline) revert NotYetExpired();
        _cancel();
    }

    function _cancel() private {
        if (state != State.Unfunded && state != State.Funded) revert InvalidState();
        uint64 qualified = IPillarHook(hook).seal();
        _settle(State.Cancelled, qualified);
    }

    function finalize() external nonReentrant {
        IPillarHook(hook).assertIdle();
        if (isTerminal()) return;
        if (state != State.Active) revert InvalidState();
        (ServiceAccounting.Clock memory clock,) = IPillarHook(hook).getClock();
        if (block.timestamp < clock.endTime) revert NotYetExpired();
        _settle(State.Settled, IPillarHook(hook).seal());
    }

    function terminateEarly() external nonReentrant {
        if (msg.sender != terms.manager) revert Unauthorized();
        if (state != State.Active) revert InvalidState();
        (ServiceAccounting.Clock memory clock,) = IPillarHook(hook).getClock();
        if (block.timestamp >= clock.endTime) revert AlreadyExpired();
        _settle(State.Terminated, IPillarHook(hook).seal());
    }

    function _settle(State reason, uint64 qualified) private {
        ServiceAccounting.Settlement memory result =
            ServiceAccounting.settle(funded ? terms.budget : 0, qualified, terms.durationSeconds, terms.platformFeeBps);
        state = reason;
        finalSettlement = result;
        totalFinalized = funded ? terms.budget : 0;
        uint256 followerPayment = result.managerPayment * followerBps / 10_000;
        finalFollowerPayment = followerPayment;
        claimable[followerRecipient] += followerPayment;
        claimable[terms.managerRecipient] += result.managerPayment - followerPayment;
        claimable[terms.platformRecipient] += result.platformFee;
        claimable[terms.buyer] += result.buyerRefund;
        emit Finalized(
            reason, qualified, result.grossEarned, result.platformFee, result.managerPayment, result.buyerRefund
        );
        if (address(registry) != address(0)) _record(reason, qualified, result);
    }

    /// @dev Best effort. The registry is only a reputation log, so a registry that reverts, burns gas
    /// or has no code must never trap the buyer's budget. The call is gas-capped and its return data is
    /// never copied. Callers must supply enough gas for the capped call, so settlement cannot be used
    /// to skip a record by starving it.
    function _record(State reason, uint64 qualified, ServiceAccounting.Settlement memory result) private {
        if (gasleft() < RECORD_GAS * 64 / 63 + RECORD_GAS_MARGIN) revert InsufficientGas();
        bytes memory data = abi.encodeCall(
            CuratorRegistry.record,
            (CuratorRegistry.Input({
                    manager: terms.manager,
                    policyVersion: IPillarVaultState(vault).policyVersion(),
                    qualifiedSeconds: qualified,
                    mandatedSeconds: terms.durationSeconds,
                    repairs: IPillarVaultState(vault).rebalanceCount(),
                    managerPayment: result.managerPayment,
                    platformFee: result.platformFee,
                    grossEarned: result.grossEarned,
                    reason: uint8(reason)
                }))
        );
        address target = address(registry);
        bool ok;
        assembly ("memory-safe") {
            ok := call(RECORD_GAS, target, 0, add(data, 0x20), mload(data), 0, 0)
        }
        if (!ok) emit RegistryRecordFailed();
    }

    function previewSettlement() external view returns (ServiceAccounting.Settlement memory result, bool provisional) {
        if (isTerminal()) return (finalSettlement, false);
        (, uint64 qualified) = IPillarHook(hook).getClock();
        return (
            ServiceAccounting.settle(funded ? terms.budget : 0, qualified, terms.durationSeconds, terms.platformFeeBps),
            true
        );
    }

    function claimFor(address beneficiary) external nonReentrant {
        if (!isTerminal()) revert InvalidState();
        uint256 amount = claimable[beneficiary];
        if (amount == 0) return;
        claimable[beneficiary] = 0;
        totalClaimed += amount;
        _transferExact(beneficiary, amount);
        emit Claimed(beneficiary, amount);
    }

    function recoverExcess() external nonReentrant {
        if (!isTerminal()) revert InvalidState();
        uint256 balance = IERC20(terms.paymentToken).balanceOf(address(this));
        uint256 outstanding = totalFinalized - totalClaimed;
        if (balance < outstanding) revert Insolvent();
        uint256 excess = balance - outstanding;
        if (excess == 0) return;
        _transferExact(terms.buyer, excess);
        emit ExcessRecovered(excess);
    }

    function _transferExact(address beneficiary, uint256 amount) private {
        IERC20 token = IERC20(terms.paymentToken);
        uint256 beforeBalance = token.balanceOf(address(this));
        uint256 beforeRecipient = token.balanceOf(beneficiary);
        token.safeTransfer(beneficiary, amount);
        if (
            token.balanceOf(address(this)) != beforeBalance - amount
                || token.balanceOf(beneficiary) != beforeRecipient + amount
        ) {
            revert UnsupportedTransfer();
        }
    }
}
