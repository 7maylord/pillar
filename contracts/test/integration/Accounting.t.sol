// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";
import {MandateTerms} from "../../src/interfaces/IPillar.sol";
import {AccountingVault} from "../fixtures/AccountingVault.sol";
import {AccountingToken} from "../fixtures/AccountingToken.sol";

contract AccountingTest is Test, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    uint160 constant PRICE = uint160(1 << 96);
    uint128 constant BUDGET = 12000e6;
    address buyer = address(0xb0b);
    address managerRecipient = address(0xcafe);
    address platform = address(0xfee);
    IPoolManager manager;
    PoolSwapTest swapRouter;
    PillarHook hook;
    AccountingVault vault;
    ServiceEscrow escrow;
    AccountingToken payment;
    AccountingToken token0;
    AccountingToken token1;
    PoolKey key;
    MandateTerms terms;

    function setUp() public {
        vm.warp(100);
        manager = IPoolManager(address(new PoolManager(address(this))));
        swapRouter = new PoolSwapTest(manager);
        payment = new AccountingToken();
        AccountingToken a = new AccountingToken();
        AccountingToken b = new AccountingToken();
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        token0.mint(address(this), 1e30);
        token1.mint(address(this), 1e30);
        _deploy(managerRecipient, platform);
    }

    function _deploy(address managerPayee, address platformPayee) internal {
        PillarHook.Config memory config = PillarHook.Config(
            Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, PRICE, 1e15, 1e15, 100, 3600
        );
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
            | Hooks.AFTER_SWAP_FLAG;
        (, bytes32 salt) = HookMiner.find(
            address(this), flags, type(PillarHook).creationCode, abi.encode(manager, address(this), config)
        );
        hook = new PillarHook{salt: salt}(manager, address(this), config);
        vault = new AccountingVault(manager, address(hook));
        key = PoolKey(config.currency0, config.currency1, config.fee, config.tickSpacing, IHooks(address(hook)));
        terms = MandateTerms(
            buyer,
            address(this),
            managerPayee,
            platformPayee,
            address(payment),
            BUDGET,
            3600,
            2000,
            1e15,
            1e15,
            100,
            500,
            hook.metricVersion(),
            key.toId()
        );
        escrow = new ServiceEscrow(terms, address(hook), address(vault), address(this));
        hook.bind(address(vault), address(escrow));
        vault.bindEscrow(address(escrow));
        manager.initialize(key, PRICE);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        token0.approve(address(swapRouter), type(uint256).max);
        token1.approve(address(swapRouter), type(uint256).max);
        payment.mint(buyer, BUDGET);
        vm.prank(buyer);
        payment.approve(address(escrow), BUDGET);
    }

    function _modify(int256 delta) internal {
        vault.modify(key, ModifyLiquidityParams(-120, 120, delta, PositionRegistry.saltFor(-120, 120)));
    }

    function _activate() internal {
        _modify(1e18);
        vm.prank(buyer);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
    }

    function _vector() internal {
        _activate();
        vm.warp(1600);
        _modify(-1e18);
        vm.warp(2200);
        _modify(1e18);
    }

    function _assertSettlement(uint64 seconds_, uint256 earned, uint256 managerAmount, uint256 fee, uint256 refund)
        internal
        view
    {
        (ServiceAccounting.Settlement memory result, bool provisional) = escrow.previewSettlement();
        assertFalse(provisional);
        assertEq(result.qualifiedSeconds, seconds_);
        assertEq(result.grossEarned, earned);
        assertEq(result.managerPayment, managerAmount);
        assertEq(result.platformFee, fee);
        assertEq(result.buyerRefund, refund);
        assertEq(managerAmount + fee + refund, BUDGET);
        assertEq(escrow.totalFinalized(), BUDGET);
    }

    function test_T11_T16_ExactVectorAndThreeIndependentClaims() public {
        _vector();
        vm.warp(10000);
        vm.prank(address(0x123));
        escrow.finalize();
        _assertSettlement(3000, 10000e6, 9500e6, 500e6, 2000e6);
        assertEq(payment.balanceOf(address(escrow)), BUDGET);
        (ServiceAccounting.Clock memory clock, uint64 projected) = hook.getClock();
        assertTrue(clock.isSealed);
        assertEq(clock.lastCheckpoint, 4600);
        assertEq(projected, 3000);
        escrow.claimFor(managerRecipient);
        escrow.claimFor(platform);
        escrow.claimFor(buyer);
        assertEq(payment.balanceOf(managerRecipient), 9500e6);
        assertEq(payment.balanceOf(platform), 500e6);
        assertEq(payment.balanceOf(buyer), 2000e6);
        assertEq(escrow.totalClaimed(), BUDGET);
        assertEq(payment.balanceOf(address(escrow)), 0);
    }

    function test_T15_EarlyExitUsesOriginalDuration() public {
        _vector();
        vm.warp(2800);
        escrow.terminateEarly();
        _assertSettlement(1200, 4000e6, 3800e6, 200e6, 8000e6);
        _modify(-1e18); // Test router can unwind without any recipient claim.
        vm.warp(10000);
        escrow.finalize();
        hook.checkpoint();
        _assertSettlement(1200, 4000e6, 3800e6, 200e6, 8000e6);
        (,,, bool active) = hook.getDepth();
        assertFalse(active);
        assertEq(hook.previewCurrentDepth().capacity0, 0);
    }

    function test_T12_NoActivityProjectionAndLateFinalization() public {
        _activate();
        vm.warp(1600);
        (ServiceAccounting.Clock memory stored, uint64 projected) = hook.getClock();
        assertEq(stored.qualifiedSeconds, 0);
        assertEq(projected, 600);
        (ServiceAccounting.Settlement memory preview, bool provisional) = escrow.previewSettlement();
        assertTrue(provisional);
        assertEq(preview.grossEarned, 2000e6);
        vm.warp(50000);
        escrow.finalize();
        _assertSettlement(3600, 12000e6, 11400e6, 600e6, 0);
    }

    function test_T13_SameTimestampTransitionsDoNotCreateTime() public {
        _activate();
        vm.warp(1600);
        _modify(-1e18);
        _modify(1e18);
        _modify(-1e18);
        hook.checkpoint();
        hook.checkpoint();
        vm.warp(2200);
        hook.checkpoint();
        (, uint64 qualified) = hook.getClock();
        assertEq(qualified, 600);
        _modify(1e18);
        _modify(-1e18);
        _modify(1e18);
        vm.warp(4600);
        escrow.finalize();
        _assertSettlement(3000, 10000e6, 9500e6, 500e6, 2000e6);
    }

    function test_T14_NoPreStartOrPostEndAndNoDuplicateActivation() public {
        _modify(1e18);
        vm.warp(900);
        hook.checkpoint();
        (, uint64 qualified) = hook.getClock();
        assertEq(qualified, 0);
        vm.prank(buyer);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
        vm.expectRevert(ServiceEscrow.InvalidState.selector);
        escrow.activate();
        vm.expectRevert(ServiceEscrow.NotYetExpired.selector);
        escrow.finalize();
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.InvalidState.selector);
        escrow.cancelBeforeActivation();
        vm.warp(4600);
        vm.expectRevert(ServiceEscrow.AlreadyExpired.selector);
        escrow.terminateEarly();
        _modify(-1e18);
        vm.warp(9999);
        escrow.finalize();
        _assertSettlement(3600, 12000e6, 11400e6, 600e6, 0);
    }

    function test_T14_OnlyManagerActivatesFundedQualifyingService() public {
        vm.expectRevert(ServiceEscrow.InvalidState.selector);
        escrow.activate();
        vm.prank(buyer);
        escrow.fund();
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.activate();
        vm.expectRevert(PillarHook.Unqualified.selector);
        escrow.activate();
        _modify(1e18);
        vm.warp(2000);
        escrow.activate(); // Activation is inclusive at the deadline.
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        assertEq(clock.startTime, 2000);
        assertEq(clock.endTime, 5600);
    }

    function test_CancelFundedAndUnfundedAndDeadlineExpiry() public {
        uint256 snapshot = vm.snapshotState();
        vm.prank(buyer);
        escrow.cancelBeforeActivation();
        assertEq(escrow.totalFinalized(), 0);
        assertEq(escrow.claimable(buyer), 0);
        assertTrue(vm.revertToState(snapshot));
        vm.prank(buyer);
        escrow.fund();
        vm.prank(buyer);
        escrow.cancelBeforeActivation();
        assertEq(escrow.claimable(buyer), BUDGET);
        escrow.claimFor(buyer);
        assertEq(payment.balanceOf(buyer), BUDGET);
        assertTrue(vm.revertToState(snapshot));
        vm.warp(2000);
        vm.expectRevert(ServiceEscrow.NotYetExpired.selector);
        escrow.expireUnactivated();
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.DeadlineExceeded.selector);
        escrow.fund();
        vm.warp(2001);
        vm.prank(address(0x123));
        escrow.expireUnactivated();
        assertEq(uint256(escrow.state()), uint256(ServiceEscrow.State.Cancelled));
    }

    function test_ActivationAfterDeadlineRejectsAndFundedExpiryRefunds() public {
        _modify(1e18);
        vm.prank(buyer);
        escrow.fund();
        vm.warp(2001);
        vm.expectRevert(ServiceEscrow.DeadlineExceeded.selector);
        escrow.activate();
        escrow.expireUnactivated();
        assertEq(escrow.claimable(buyer), BUDGET);
    }

    function test_T17_UnboundEscrowCannotAcceptFunds() public {
        ServiceEscrow unbound = new ServiceEscrow(terms, address(hook), address(vault), address(this));
        vm.prank(buyer);
        payment.approve(address(unbound), BUDGET);
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.InvalidBinding.selector);
        unbound.fund();
        assertEq(payment.balanceOf(address(unbound)), 0);
        assertEq(payment.balanceOf(buyer), BUDGET);
    }

    function test_T17_BuyerCannotBeChargedMoreThanBudget() public {
        payment.mint(buyer, BUDGET / 100);
        uint256 beforeBalance = payment.balanceOf(buyer);
        payment.setSenderTaxed(true);
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.UnsupportedTransfer.selector);
        escrow.fund();
        assertEq(payment.balanceOf(buyer), beforeBalance);
        assertEq(payment.balanceOf(address(escrow)), 0);
        assertFalse(escrow.funded());
    }

    function test_T17_ExactFundingRejectsTaxAndIsOneTime() public {
        payment.setTaxed(true);
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.UnsupportedTransfer.selector);
        escrow.fund();
        assertEq(payment.balanceOf(buyer), BUDGET);
        assertEq(payment.balanceOf(address(escrow)), 0);
        payment.setTaxed(false);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.fund();
        vm.prank(buyer);
        escrow.fund();
        vm.prank(buyer);
        vm.expectRevert(ServiceEscrow.InvalidState.selector);
        escrow.fund();
    }

    function test_T18_RepeatedSettlementClaimsAndCoincidentRecipients() public {
        _deploy(buyer, buyer);
        _vector();
        vm.warp(4600);
        escrow.finalize();
        assertEq(escrow.claimable(buyer), BUDGET);
        escrow.finalize();
        escrow.claimFor(buyer);
        escrow.claimFor(buyer);
        escrow.finalize();
        assertEq(escrow.totalClaimed(), BUDGET);
        assertEq(escrow.claimable(buyer), 0);
    }

    function test_T18_ClaimsCannotReenterOrRedirect() public {
        _vector();
        vm.warp(4600);
        escrow.finalize();
        payment.setReentry(address(escrow), abi.encodeCall(escrow.claimFor, (managerRecipient)));
        vm.prank(address(0xbad));
        escrow.claimFor(managerRecipient);
        assertFalse(payment.reentrySucceeded());
        assertEq(payment.balanceOf(managerRecipient), 9500e6);
        assertEq(payment.balanceOf(address(0xbad)), 0);
        assertEq(escrow.totalClaimed(), 9500e6);
    }

    function test_T19_RecipientFailureDoesNotBlockOtherClaims() public {
        _vector();
        vm.warp(4600);
        escrow.finalize();
        payment.setBlocked(managerRecipient);
        vm.expectRevert(AccountingToken.TransferBlocked.selector);
        escrow.claimFor(managerRecipient);
        assertEq(escrow.claimable(managerRecipient), 9500e6);
        assertEq(escrow.totalClaimed(), 0);
        escrow.claimFor(platform);
        escrow.claimFor(buyer);
        assertEq(payment.balanceOf(address(escrow)), 9500e6);
        payment.setBlocked(address(0));
        escrow.claimFor(managerRecipient);
        assertEq(payment.balanceOf(address(escrow)), 0);
    }

    function test_T17_T18_OutgoingTaxAndFalseReturnRevertOnlyThatClaim() public {
        _activate();
        vm.warp(4600);
        escrow.finalize();
        payment.setTaxed(true);
        vm.expectRevert(ServiceEscrow.UnsupportedTransfer.selector);
        escrow.claimFor(managerRecipient);
        assertEq(escrow.claimable(managerRecipient), 11400e6);
        payment.setTaxed(false);
        payment.setReturnFalse(true);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(payment)));
        escrow.claimFor(managerRecipient);
        assertEq(escrow.totalClaimed(), 0);
    }

    function test_ExcessRecoveryCannotConsumeEntitlements() public {
        payment.mint(address(escrow), 777);
        _vector();
        vm.expectRevert(ServiceEscrow.InvalidState.selector);
        escrow.recoverExcess();
        vm.warp(4600);
        escrow.finalize();
        escrow.recoverExcess();
        assertEq(payment.balanceOf(buyer), 777);
        assertEq(payment.balanceOf(address(escrow)), BUDGET);
        escrow.claimFor(platform);
        payment.mint(address(escrow), 333);
        escrow.recoverExcess();
        assertEq(payment.balanceOf(address(escrow)), BUDGET - 500e6);
        assertEq(escrow.totalFinalized(), BUDGET);
    }

    function test_LifecycleCallsRejectDuringRealUnlockAndVaultOperation() public {
        _modify(1e18);
        vm.prank(buyer);
        escrow.fund();
        vm.warp(1000);
        _probeUnlock(address(escrow), abi.encodeCall(escrow.activate, ()));
        escrow.activate();
        vm.warp(1600);
        _probeUnlock(address(hook), abi.encodeCall(hook.checkpoint, ()));
        _probeUnlock(address(escrow), abi.encodeCall(escrow.terminateEarly, ()));
        vm.warp(4600);
        _probeUnlock(address(escrow), abi.encodeCall(escrow.finalize, ()));
        (bool success, bytes memory reason) = vault.probeBusy(address(hook), abi.encodeCall(hook.checkpoint, ()));
        assertFalse(success);
        assertEq(reason, abi.encodeWithSelector(PillarHook.VaultOperationInProgress.selector));
        escrow.finalize();
        _assertSettlement(3600, 12000e6, 11400e6, 600e6, 0);
    }

    function _probeUnlock(address target, bytes memory data) internal {
        bytes memory result = manager.unlock(abi.encode(target, data));
        (bool success, bytes memory reason) = abi.decode(result, (bool, bytes));
        assertFalse(success);
        assertEq(reason, abi.encodeWithSelector(PillarHook.PoolManagerUnlocked.selector));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(manager));
        (address target, bytes memory callData) = abi.decode(data, (address, bytes));
        (bool success, bytes memory reason) = target.call(callData);
        return abi.encode(success, reason);
    }

    function test_SwapShortfallAccruesOldStateAndDoesNotBlockSwaps() public {
        _activate();
        vm.warp(1600);
        swapRouter.swap(
            key,
            SwapParams(true, -int256(1e20), TickMath.getSqrtPriceAtTick(-180)),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        (,, bool qualified,) = hook.getDepth();
        assertFalse(qualified);
        vm.warp(2200);
        swapRouter.swap(key, SwapParams(false, -int256(1e20), PRICE), PoolSwapTest.TestSettings(false, false), "");
        (,, qualified,) = hook.getDepth();
        assertTrue(qualified);
        vm.warp(4600);
        escrow.finalize();
        _assertSettlement(3000, 10000e6, 9500e6, 500e6, 2000e6);
    }

    function test_BindingsAndTermsHashCannotBeChanged() public {
        assertEq(hook.termsHash(), escrow.termsHash());
        assertEq(hook.termsHash(), keccak256(abi.encode(block.chainid, terms, address(hook), address(vault))));
        vm.expectRevert(PillarHook.AlreadyBound.selector);
        hook.bind(address(vault), address(escrow));
        vm.prank(buyer);
        vm.expectRevert(PillarHook.Unauthorized.selector);
        hook.bind(address(vault), address(escrow));
        vm.expectRevert(PillarHook.Unauthorized.selector);
        hook.start();
        vm.expectRevert(PillarHook.Unauthorized.selector);
        hook.seal();
    }

    function _unboundHook() internal returns (PillarHook candidate) {
        PillarHook.Config memory config = hook.getConfig();
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
            | Hooks.AFTER_SWAP_FLAG;
        (, bytes32 salt) = HookMiner.find(
            address(this), flags, type(PillarHook).creationCode, abi.encode(manager, address(this), config)
        );
        candidate = new PillarHook{salt: salt}(manager, address(this), config);
    }

    function test_T03_ProductBindingRejectsMismatchedTerms() public {
        PillarHook candidate = _unboundHook();
        AccountingVault capital = new AccountingVault(manager, address(candidate));
        for (uint256 i; i < 6; ++i) {
            MandateTerms memory bad = escrow.getTerms();
            bad.poolId = candidate.poolId();
            if (i == 0) ++bad.target0NetInput;
            if (i == 1) ++bad.target1NetInput;
            if (i == 2) ++bad.durationSeconds;
            if (i == 3) ++bad.maxPriceMoveBps;
            if (i == 4) bad.poolId = key.toId();
            if (i == 5) bad.manager = buyer;
            ServiceEscrow badEscrow = new ServiceEscrow(bad, address(candidate), address(capital), address(this));
            vm.expectRevert(PillarHook.InvalidBinding.selector);
            candidate.bind(address(capital), address(badEscrow));
            assertEq(candidate.vault(), address(0));
        }
    }

    function test_T03_ProductInitializationRequiresCompleteBindingAndExactConfiguration() public {
        PillarHook candidate = _unboundHook();
        AccountingVault capital = new AccountingVault(manager, address(candidate));
        PoolKey memory candidateKey = key;
        candidateKey.hooks = IHooks(address(candidate));
        MandateTerms memory candidateTerms = escrow.getTerms();
        candidateTerms.poolId = candidate.poolId();
        ServiceEscrow service = new ServiceEscrow(candidateTerms, address(candidate), address(capital), address(this));
        _expectInitializationError(candidate, PillarHook.InvalidBinding.selector);
        manager.initialize(candidateKey, PRICE);
        candidate.bind(address(capital), address(service));
        _expectInitializationError(candidate, PillarHook.InvalidBinding.selector);
        manager.initialize(candidateKey, PRICE);
        capital.bindEscrow(address(service));
        _expectInitializationError(candidate, PillarHook.InvalidConfiguration.selector);
        manager.initialize(candidateKey, PRICE + 1);
        _expectInitializationError(candidate, PillarHook.Unauthorized.selector);
        vm.prank(buyer);
        manager.initialize(candidateKey, PRICE);
        candidateKey.fee = 500;
        _expectInitializationError(candidate, PillarHook.InvalidPoolId.selector);
        manager.initialize(candidateKey, PRICE);
        candidateKey.fee = 3000;
        manager.initialize(candidateKey, PRICE);
        assertTrue(candidate.initialized());
    }

    function _expectInitializationError(PillarHook target, bytes4 reason) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(target),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(reason),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
    }

    function test_T04_ProductCallbacksRejectCallerAndWrongPool() public {
        bytes[] memory calls = _callbackPayloads(key);
        for (uint256 i; i < calls.length; ++i) {
            (bool success, bytes memory result) = address(hook).call(calls[i]);
            assertFalse(success);
            assertEq(result, abi.encodeWithSelector(BaseHook.NotPoolManager.selector));
        }
        PoolKey memory wrong = key;
        wrong.fee = 500;
        calls = _callbackPayloads(wrong);
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(address(manager));
            (bool success, bytes memory result) = address(hook).call(calls[i]);
            assertFalse(success);
            assertEq(result, abi.encodeWithSelector(PillarHook.InvalidPoolId.selector));
        }
    }

    function _callbackPayloads(PoolKey memory poolKey) internal view returns (bytes[] memory payloads) {
        payloads = new bytes[](7);
        ModifyLiquidityParams memory params = ModifyLiquidityParams(-120, 120, 1, PositionRegistry.saltFor(-120, 120));
        SwapParams memory swap = SwapParams(true, -1, PRICE - 1);
        payloads[0] = abi.encodeCall(IHooks.beforeInitialize, (address(this), poolKey, PRICE));
        payloads[1] = abi.encodeCall(IHooks.beforeAddLiquidity, (address(vault), poolKey, params, ""));
        payloads[2] = abi.encodeCall(
            IHooks.afterAddLiquidity,
            (address(vault), poolKey, params, BalanceDeltaLibrary.ZERO_DELTA, BalanceDeltaLibrary.ZERO_DELTA, "")
        );
        payloads[3] = abi.encodeCall(IHooks.beforeRemoveLiquidity, (address(vault), poolKey, params, ""));
        payloads[4] = abi.encodeCall(
            IHooks.afterRemoveLiquidity,
            (address(vault), poolKey, params, BalanceDeltaLibrary.ZERO_DELTA, BalanceDeltaLibrary.ZERO_DELTA, "")
        );
        payloads[5] = abi.encodeCall(IHooks.beforeSwap, (address(swapRouter), poolKey, swap, ""));
        payloads[6] =
            abi.encodeCall(IHooks.afterSwap, (address(swapRouter), poolKey, swap, BalanceDeltaLibrary.ZERO_DELTA, ""));
    }
}
