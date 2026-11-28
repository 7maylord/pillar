// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {VaultFixture} from "../fixtures/VaultFixture.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {FollowerBook} from "../../src/FollowerBook.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

// Tests the same policy validator at global boundaries, where two-direction service may be impossible.
contract PolicyHarness is PillarVault {
    constructor(IPoolManager core, PillarHook hook_)
        PillarVault(core, hook_, msg.sender, msg.sender, Policy.defaults(hook_))
    {}

    function validate(Target[] calldata targets, int24 tick) external view {
        _validateTargets(targets, tick);
    }
}

contract RebalanceTest is VaultFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    address constant OPERATOR = address(0x0b07);

    function _plan(int24 center, uint128 liquidity) internal view returns (PillarVault.RebalancePlan memory plan) {
        plan.nonce = vault.operationNonce();
        plan.deadline = uint64(block.timestamp + 60);
        (, plan.expectedTick,,) = core.getSlot0(key.toId());
        plan.maxTickDrift = 60;
        plan.targets = new PillarVault.Target[](1);
        plan.targets[0] = PillarVault.Target(center - 120, center + 120, liquidity);
        plan.maxAmount0 = type(uint256).max;
        plan.maxAmount1 = type(uint256).max;
    }

    function _digest() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                _financialDigest(),
                hook.getPositions(),
                hook.previewCurrentDepth(),
                vault.operationNonce(),
                vault.lastRebalanceAt(),
                vault.operationInProgress()
            )
        );
    }

    function _financialDigest() internal view returns (bytes32) {
        (ServiceAccounting.Clock memory clock, uint64 projected) = hook.getClock();
        (ServiceAccounting.Settlement memory settlement, bool provisional) = escrow.previewSettlement();
        return keccak256(
            abi.encode(
                clock,
                projected,
                settlement,
                provisional,
                token0.balanceOf(address(vault)),
                token1.balanceOf(address(vault)),
                token0.balanceOf(address(core)),
                token1.balanceOf(address(core)),
                token0.balanceOf(address(escrow))
            )
        );
    }

    function _fails(PillarVault.RebalancePlan memory plan, bytes4 error_) internal {
        bytes32 before_ = _digest();
        PositionRegistry.Position[3] memory positions = hook.getPositions();
        vm.expectPartialRevert(error_);
        vault.rebalance(plan);
        assertEq(_digest(), before_);
        for (uint256 i; i < 3; ++i) {
            if (positions[i].range.liquidity != 0) {
                assertEq(
                    _liquidity(address(vault), positions[i].tickLower, positions[i].tickUpper),
                    positions[i].range.liquidity
                );
            }
        }
        _assertSettled();
    }

    function test_T22_OperatorRepairsShortfallAndExactServiceVector() public {
        FollowerBook book = new FollowerBook(token0, token1, address(escrow));
        escrow.setFollowerRecipient(address(book), 1000);
        address alice = address(0xa11ce);
        address bob = address(0xb0b2);
        _follow(book, alice, 6_000e6);
        _follow(book, bob, 4_000e6);
        _activate();
        vault.setOperator(OPERATOR);
        vm.warp(1600);
        _swap(true, -180);
        (,, bool qualified,) = hook.getDepth();
        assertFalse(qualified);
        vm.warp(2200);
        PillarVault.RebalancePlan memory plan = _plan(-180, 1e18);
        uint256 nonce = plan.nonce;
        uint256 operator0 = token0.balanceOf(OPERATOR);
        uint256 operator1 = token1.balanceOf(OPERATOR);
        vm.prank(OPERATOR);
        vault.rebalance(plan);
        assertEq(_liquidity(address(vault), -120, 120), 0);
        assertEq(_liquidity(address(vault), -300, -60), 1e18);
        (,, qualified,) = hook.getDepth();
        assertTrue(qualified);
        assertEq(vault.operationNonce(), nonce + 1);
        assertEq(vault.lastRebalanceAt(), 2200);
        assertEq(token0.balanceOf(OPERATOR), operator0);
        assertEq(token1.balanceOf(OPERATOR), operator1);
        _assertSettled();
        (, uint64 accrued) = hook.getClock();
        assertEq(accrued, 600);
        vm.warp(4600);
        escrow.finalize();
        (ServiceAccounting.Settlement memory result,) = escrow.previewSettlement();
        assertEq(result.qualifiedSeconds, 3000);
        assertEq(result.managerPayment, 9500e6);
        assertEq(result.platformFee, 500e6);
        assertEq(result.buyerRefund, 2000e6);
        escrow.claimFor(BUYER);
        escrow.claimFor(PLATFORM);
        escrow.claimFor(PAYEE);
        book.claimYieldFor(alice);
        book.claimYieldFor(bob);
        assertEq(token0.balanceOf(BUYER), 2_000e6);
        assertEq(token0.balanceOf(PLATFORM), 500e6);
        assertEq(token0.balanceOf(PAYEE), 8_550e6);
        assertEq(token0.balanceOf(alice), 570e6);
        assertEq(token0.balanceOf(bob), 380e6);
        vm.prank(alice);
        book.redeem(6_000e6);
        vm.prank(bob);
        book.redeem(4_000e6);
        assertEq(token0.balanceOf(alice), 6_570e6);
        assertEq(token0.balanceOf(bob), 4_380e6);
        assertEq(token0.balanceOf(address(book)), 0);
    }

    function _follow(FollowerBook book, address holder, uint256 amount) private {
        token0.mint(holder, amount);
        vm.startPrank(holder);
        token0.approve(address(book), amount);
        book.deposit(amount, 0);
        vm.stopPrank();
    }

    function test_T22_ThreeOldPositionsReplacedBeforeThreeTargetsAdded() public {
        _seed();
        vault.addLiquidity(-240, 240, 1e18);
        vault.addLiquidity(-360, 360, 1e18);
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 2e18);
        plan.targets = new PillarVault.Target[](3);
        plan.targets[0] = PillarVault.Target(-600, 600, 2e18);
        plan.targets[1] = PillarVault.Target(-480, -120, 3e18);
        plan.targets[2] = PillarVault.Target(120, 480, 4e18);
        vault.rebalance(plan);
        assertEq(_liquidity(address(vault), -120, 120), 0);
        assertEq(_liquidity(address(vault), -240, 240), 0);
        assertEq(_liquidity(address(vault), -360, 360), 0);
        PositionRegistry.Position[3] memory positions = hook.getPositions();
        for (uint256 i; i < 3; ++i) {
            assertEq(positions[i].tickLower, plan.targets[i].lower);
            assertEq(positions[i].range.liquidity, plan.targets[i].liquidity);
            assertEq(
                _liquidity(address(vault), plan.targets[i].lower, plan.targets[i].upper), plan.targets[i].liquidity
            );
        }
        _assertSettled();
    }

    function test_T22_ExistingInternalCreditsFundReplacementWithNoIdleContribution() public {
        _seed();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 5e17);
        plan.maxAmount0 = 0;
        plan.maxAmount1 = 0;
        vault.rebalance(plan);
        assertGt(token0.balanceOf(address(vault)), 0);
        assertGt(token1.balanceOf(address(vault)), 0);
        assertEq(_liquidity(address(vault), -120, 120), 5e17);
        _assertSettled();
    }

    function test_T23_NeedsInventoryRollbackThenManagerTopUpRepairs() public {
        _seed();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
        vm.warp(1600);
        _swap(true, -180);
        vm.warp(2200);
        PillarVault.RebalancePlan memory plan = _plan(-180, 1e18);
        _fails(plan, PillarVault.NeedsInventory.selector);
        assertEq(_liquidity(address(vault), -300, -60), 0);
        vault.deposit(0, 1e18);
        vault.rebalance(plan);
        assertEq(vault.operationNonce(), 1);
        _assertSettled();
    }

    function test_T23_ContributionIdleAndQualificationPostconditionsRollback() public {
        _activate();
        vm.warp(1600);
        PillarVault.RebalancePlan memory plan = _plan(0, 2e18);
        plan.maxAmount0 = 0;
        _fails(plan, PillarVault.ContributionExceeded.selector);
        plan.maxAmount0 = type(uint256).max;
        plan.maxAmount1 = 0;
        _fails(plan, PillarVault.ContributionExceeded.selector);
        plan.maxAmount1 = type(uint256).max;
        plan.minIdle0 = token0.balanceOf(address(vault));
        _fails(plan, PillarVault.IdleBalanceTooLow.selector);
        plan.minIdle0 = 0;
        plan.minIdle1 = token1.balanceOf(address(vault));
        _fails(plan, PillarVault.IdleBalanceTooLow.selector);
        plan.minIdle1 = 0;
        plan.targets[0].liquidity = 1;
        _fails(plan, PillarVault.UnqualifiedRepair.selector);
        plan.targets[0].liquidity = 2e18;
        vault.rebalance(plan);
        assertEq(vault.operationNonce(), 1);
        assertEq(vault.lastRebalanceAt(), 1600);
    }

    function test_T23_ExactContributionAndIdleBoundsAreInclusive() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 2e18);
        uint256 before0 = token0.balanceOf(address(vault));
        uint256 before1 = token1.balanceOf(address(vault));
        uint256 snapshot = vm.snapshotState();
        vault.rebalance(plan);
        plan.minIdle0 = token0.balanceOf(address(vault));
        plan.minIdle1 = token1.balanceOf(address(vault));
        plan.maxAmount0 = before0 - plan.minIdle0;
        plan.maxAmount1 = before1 - plan.minIdle1;
        assertTrue(vm.revertToState(snapshot));
        plan.maxAmount0--;
        _fails(plan, PillarVault.ContributionExceeded.selector);
        plan.maxAmount0++;
        plan.maxAmount1--;
        _fails(plan, PillarVault.ContributionExceeded.selector);
        plan.maxAmount1++;
        plan.minIdle0++;
        _fails(plan, PillarVault.IdleBalanceTooLow.selector);
        plan.minIdle0--;
        plan.minIdle1++;
        _fails(plan, PillarVault.IdleBalanceTooLow.selector);
        plan.minIdle1--;
        vault.rebalance(plan);
        assertEq(token0.balanceOf(address(vault)), plan.minIdle0);
        assertEq(token1.balanceOf(address(vault)), plan.minIdle1);
        _assertSettled();
    }

    function test_T23_NonceDeadlineAndTickDriftBoundaries() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 1e18);
        plan.nonce++;
        _fails(plan, PillarVault.InvalidNonce.selector);
        plan.nonce--;
        plan.deadline = uint64(block.timestamp - 1);
        _fails(plan, PillarVault.InvalidDeadline.selector);
        plan.deadline = uint64(block.timestamp + 61);
        _fails(plan, PillarVault.InvalidDeadline.selector);
        plan.deadline = uint64(block.timestamp);
        plan.maxTickDrift = 61;
        _fails(plan, PillarVault.TickDrift.selector);
        plan.maxTickDrift = 60;
        plan.expectedTick = 61;
        _fails(plan, PillarVault.TickDrift.selector);
        plan.expectedTick = TickMath.MAX_TICK + 1;
        _fails(plan, PillarVault.TickDrift.selector);
        plan.expectedTick = -60;
        vault.rebalance(plan);
        _assertSettled();
    }

    function test_T23_StalePricePlanFailsAndFreshAlignedPlanSucceeds() public {
        _activate();
        PillarVault.RebalancePlan memory stale = _plan(0, 1e18);
        stale.maxTickDrift = 0;
        _swap(true, -1);
        _fails(stale, PillarVault.TickDrift.selector);
        PillarVault.RebalancePlan memory fresh = _plan(-60, 1e18);
        fresh.maxTickDrift = 0;
        vault.rebalance(fresh);
        assertEq(_liquidity(address(vault), -180, 60), 1e18);
    }

    function test_T23_RangeCountWidthsSpacingDuplicatesAndLiquidity() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 1e18);
        plan.targets = new PillarVault.Target[](0);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets = new PillarVault.Target[](4);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan = _plan(0, 1e18);
        plan.targets[0].lower = -119;
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-60, 60, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-6060, 6060, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(120, -120, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(TickMath.MIN_TICK - 1, 120, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-120, TickMath.MAX_TICK + 1, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-120, 120, 0);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0].liquidity = vault.maxPositionLiquidity() + 1;
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets = new PillarVault.Target[](2);
        plan.targets[0] = PillarVault.Target(-120, 120, 1e18);
        plan.targets[1] = plan.targets[0];
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[1] = PillarVault.Target(540, 780, 1e18);
        _fails(plan, PillarVault.CenterShift.selector);
        plan.targets[1] = PillarVault.Target(480, 720, 1e18);
        vault.rebalance(plan);
        _assertSettled();
    }

    function test_T23_CooldownInclusiveBoundaryAndReplay() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 1e18);
        vault.rebalance(plan);
        (PillarVault.RebalanceStatus status, uint256 nonce, uint256 nextAt) = vault.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.Cooldown));
        assertEq(nonce, 1);
        assertEq(nextAt, 1060);
        _fails(_plan(0, 1e18), PillarVault.RebalanceUnavailable.selector);
        vm.warp(1059);
        _fails(_plan(0, 1e18), PillarVault.RebalanceUnavailable.selector);
        vm.warp(1060);
        _fails(plan, PillarVault.InvalidNonce.selector);
        vault.rebalance(_plan(0, 1e18));
        assertEq(vault.operationNonce(), 2);
        assertEq(vault.lastRebalanceAt(), 1060);
        (, uint64 qualified) = hook.getClock();
        assertEq(qualified, 60);
    }

    function test_T24_OperatorCannotWithdrawChangeRolesOrControlService() public {
        _activate();
        vault.setOperator(OPERATOR);
        bytes[] memory calls = new bytes[](5);
        calls[0] = abi.encodeCall(vault.withdraw, (1, 1));
        calls[1] = abi.encodeCall(vault.unwind, ());
        calls[2] = abi.encodeCall(vault.setOperator, (OPERATOR));
        calls[3] = abi.encodeCall(vault.deposit, (1, 1));
        calls[4] = abi.encodeCall(vault.addLiquidity, (-120, 120, 1));
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(OPERATOR);
            (bool ok, bytes memory reason) = address(vault).call(calls[i]);
            assertFalse(ok);
            assertEq(reason, abi.encodeWithSelector(PillarVault.Unauthorized.selector));
        }
        vm.prank(OPERATOR);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.terminateEarly();
        vm.prank(OPERATOR);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.activate();
        vm.prank(OPERATOR);
        (bool arbitrary,) = address(vault)
            .call(
                abi.encodeWithSignature(
                    "execute(address,bytes)",
                    address(token0),
                    abi.encodeWithSignature("transfer(address,uint256)", OPERATOR, 1)
                )
            );
        assertFalse(arbitrary);
        _swap(true, -30);
        uint256 before0 = token0.balanceOf(address(vault));
        vm.prank(OPERATOR);
        vault.collectFees();
        assertGt(token0.balanceOf(address(vault)), before0);
        assertEq(token0.balanceOf(OPERATOR), 0);
        assertEq(token1.balanceOf(OPERATOR), 0);
        _assertSettled();
    }

    function test_T24_RotationInvalidatesPlansAndZeroDisablesAutomation() public {
        _activate();
        vault.setOperator(OPERATOR);
        PillarVault.RebalancePlan memory stale = _plan(0, 1e18);
        vault.setOperator(address(0));
        vm.prank(OPERATOR);
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.rebalance(stale);
        vm.prank(OPERATOR);
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.collectFees();
        vault.setOperator(OPERATOR);
        _fails(stale, PillarVault.InvalidNonce.selector);
        assertEq(vault.lastRebalanceAt(), 0);
        vm.warp(1100);
        (, uint64 accrued) = hook.getClock();
        assertEq(accrued, 100);
        PillarVault.RebalancePlan memory fresh = _plan(0, 1e18);
        vm.prank(OPERATOR);
        vault.rebalance(fresh);
        assertEq(vault.operationNonce(), 4);
    }

    function test_ServiceStateAndReadinessReasons() public {
        (PillarVault.RebalanceStatus status,,) = vault.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.NotActive));
        _fails(_plan(0, 1e18), PillarVault.RebalanceUnavailable.selector);
        _activate();
        (status,,) = vault.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.Ready));
        vm.warp(4600);
        (status,,) = vault.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.Expired));
        _fails(_plan(0, 1e18), PillarVault.RebalanceUnavailable.selector);
        escrow.finalize();
        (status,,) = vault.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.NotActive));
        _fails(_plan(0, 1e18), PillarVault.RebalanceUnavailable.selector);
        PillarVault unbound = new PillarVault(core, hook, address(this), address(this), Policy.defaults(hook));
        (status,,) = unbound.canRebalance();
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.Unbound));
        assertEq(unbound.policyHash(), vault.policyHash());
    }

    function test_RebalanceAndRotationRejectNestedExecution() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(0, 2e18);
        _probeUnlock(address(vault), abi.encodeCall(vault.rebalance, (plan)), PillarVault.PoolManagerUnlocked.selector);
        _probeUnlock(
            address(vault), abi.encodeCall(vault.setOperator, (OPERATOR)), PillarVault.PoolManagerUnlocked.selector
        );
        _setProbe(address(vault), abi.encodeCall(vault.rebalance, (plan)), false);
        vault.rebalance(plan);
        _assertProbe(PillarVault.OperationInProgress.selector);
        vm.warp(1060);
        _setProbe(address(vault), abi.encodeCall(vault.setOperator, (OPERATOR)), false);
        vault.rebalance(_plan(0, 3e18));
        _assertProbe(PillarVault.OperationInProgress.selector);
        assertEq(vault.operator(), address(0));
        _assertSettled();
    }

    function test_ReadinessReportsRealUnlockAndTransferOperation() public {
        _activate();
        bytes memory response = core.unlock(abi.encode(address(vault), abi.encodeCall(vault.canRebalance, ())));
        (bool ok, bytes memory result) = abi.decode(response, (bool, bytes));
        assertTrue(ok);
        (PillarVault.RebalanceStatus status,,) = abi.decode(result, (PillarVault.RebalanceStatus, uint256, uint256));
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.CoreUnlocked));
        _setProbe(address(vault), abi.encodeCall(vault.canRebalance, ()), false);
        vault.deposit(1, 0);
        assertTrue(probeSuccess);
        (status,,) = abi.decode(probeReason, (PillarVault.RebalanceStatus, uint256, uint256));
        assertEq(uint256(status), uint256(PillarVault.RebalanceStatus.Busy));
        _assertSettled();
    }

    function test_MainRangeMustBeCenteredAndMaxWidthIsAccepted() public {
        _activate();
        PillarVault.RebalancePlan memory plan = _plan(60, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-120, 180, 1e18);
        _fails(plan, PillarVault.InvalidTargets.selector);
        plan.targets[0] = PillarVault.Target(-6000, 6000, 1e18);
        vault.rebalance(plan);
        assertEq(_liquidity(address(vault), -6000, 6000), 1e18);
        _assertSettled();
    }

    function test_PolicyAlignmentAndClampingAtGlobalLimits() public {
        vault.deposit(1e20, 1e20);
        PolicyHarness harness = new PolicyHarness(core, hook);
        PillarVault.Target[] memory targets = new PillarVault.Target[](1);
        int24 minTick = TickMath.minUsableTick(60);
        int24 maxTick = TickMath.maxUsableTick(60);
        vault.addLiquidity(minTick, minTick + 240, 1);
        targets[0] = PillarVault.Target(minTick, minTick + 240, 1);
        harness.validate(targets, TickMath.MIN_TICK);
        targets[0].lower -= 60;
        vm.expectRevert(PillarVault.InvalidTargets.selector);
        harness.validate(targets, TickMath.MIN_TICK);
        vault.unwind();
        vault.addLiquidity(maxTick - 240, maxTick, 1);
        targets[0] = PillarVault.Target(maxTick - 240, maxTick, 1);
        harness.validate(targets, TickMath.MAX_TICK);
        targets[0].upper += 60;
        vm.expectRevert(PillarVault.InvalidTargets.selector);
        harness.validate(targets, TickMath.MAX_TICK);
        vault.unwind();
        vault.addLiquidity(-120, 120, 1);
        targets[0] = PillarVault.Target(-180, 60, 1);
        harness.validate(targets, -1);
        harness.validate(targets, -60);
        targets[0] = PillarVault.Target(-240, 0, 1);
        harness.validate(targets, -61);
        targets[0] = PillarVault.Target(-120, 120, 1);
        harness.validate(targets, 0);
        harness.validate(targets, 59);
        targets[0] = PillarVault.Target(-60, 180, 1);
        harness.validate(targets, 60);
    }

    function testFuzz_T22_RecenterBothDirectionsAndPreserveCustody(uint16 rawTick, bool negative, uint128 rawLiquidity)
        public
    {
        _activate();
        int24 tick = int24(int256(bound(rawTick, 1, 599)));
        if (negative) tick = -tick;
        _swap(negative, tick);
        (, int24 actual,,) = core.getSlot0(key.toId());
        int24 center = actual >= 0 ? (actual / 60) * 60 : -int24((uint24(-actual) + 59) / 60) * 60;
        uint128 liquidity = uint128(bound(rawLiquidity, 1e18, 1e21));
        uint256 total0 = token0.balanceOf(address(vault)) + token0.balanceOf(address(core));
        uint256 total1 = token1.balanceOf(address(vault)) + token1.balanceOf(address(core));
        vault.rebalance(_plan(center, liquidity));
        assertEq(token0.balanceOf(address(vault)) + token0.balanceOf(address(core)), total0);
        assertEq(token1.balanceOf(address(vault)) + token1.balanceOf(address(core)), total1);
        assertEq(_liquidity(address(vault), center - 120, center + 120), liquidity);
        (,, bool qualified,) = hook.getDepth();
        assertTrue(qualified);
        _assertSettled();
    }
}
