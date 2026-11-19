// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";

contract ServiceAccountingHarness {
    using ServiceAccounting for ServiceAccounting.Clock;
    ServiceAccounting.Clock private clock;

    function start(uint64 duration) external {
        clock.currentlyQualified = true;
        clock.start(duration);
    }

    function change(bool qualified) external {
        clock.checkpoint();
        if (!clock.isSealed) clock.currentlyQualified = qualified;
    }

    function seal() external returns (uint64) {
        return clock.seal();
    }

    function preview() external view returns (uint64) {
        return clock.preview();
    }

    function read() external view returns (ServiceAccounting.Clock memory) {
        return clock;
    }

    function settle(uint128 budget, uint64 qualified, uint64 duration, uint16 fee)
        external
        pure
        returns (ServiceAccounting.Settlement memory)
    {
        return ServiceAccounting.settle(budget, qualified, duration, fee);
    }
}

contract ServiceAccountingTest is Test {
    ServiceAccountingHarness harness = new ServiceAccountingHarness();

    function testFuzz_T16_SettlementConservation(uint128 budget, uint64 rawDuration, uint64 rawQualified, uint16 rawFee)
        public
        pure
    {
        uint64 duration = uint64(bound(rawDuration, 60, 2_592_000));
        uint64 qualified = uint64(bound(rawQualified, 0, duration));
        uint16 fee = uint16(bound(rawFee, 0, 1000));
        ServiceAccounting.Settlement memory result = ServiceAccounting.settle(budget, qualified, duration, fee);
        assertEq(result.managerPayment + result.platformFee + result.buyerRefund, budget);
        assertLe(result.grossEarned, budget);
        assertLe(result.platformFee, result.grossEarned / 10);
        assertEq(result.grossEarned, uint256(budget) * qualified / duration);
        if (qualified == duration) assertEq(result.buyerRefund, 0);
        if (qualified == 0) assertEq(result.managerPayment + result.platformFee, 0);
    }

    function testFuzz_T11_T13_ClockTransitionsAndSealing(uint256 seed) public {
        vm.warp(1000);
        harness.start(3600);
        uint256 time = 1000;
        uint256 expected;
        bool previous = true;
        for (uint256 i; i < 16; ++i) {
            uint256 value = uint256(keccak256(abi.encode(seed, i)));
            uint256 next = time + value % 900;
            uint256 clippedTime = time < 4600 ? time : 4600;
            uint256 clippedNext = next < 4600 ? next : 4600;
            if (previous) expected += clippedNext - clippedTime;
            vm.warp(next);
            previous = value & 1 == 1;
            harness.change(previous);
            assertEq(harness.preview(), expected);
            assertLe(harness.read().lastCheckpoint, 4600);
            time = next;
        }
        assertEq(harness.seal(), expected);
        vm.warp(time + 1 days);
        harness.change(!previous);
        assertEq(harness.preview(), expected);
        assertEq(harness.seal(), expected);
    }

    function test_T14_ClockRejectsTimestampOverflowRestartAndCancelledStart() public {
        vm.warp(type(uint64).max - 10);
        vm.expectRevert(ServiceAccounting.InvalidClockState.selector);
        harness.start(60);
        vm.warp(0);
        harness.start(60);
        vm.warp(1);
        assertEq(harness.preview(), 1);
        vm.expectRevert(ServiceAccounting.InvalidClockState.selector);
        harness.start(60);
        harness.seal();
        vm.expectRevert(ServiceAccounting.InvalidClockState.selector);
        harness.start(60);
        ServiceAccountingHarness cancelled = new ServiceAccountingHarness();
        cancelled.seal();
        vm.expectRevert(ServiceAccounting.InvalidClockState.selector);
        cancelled.start(60);
    }

    function test_T16_InvalidAccountingAndTinyBudgetRounding() public {
        vm.expectRevert(ServiceAccounting.InvalidAccountingInput.selector);
        harness.settle(100, 1, 0, 500);
        vm.expectRevert(ServiceAccounting.InvalidAccountingInput.selector);
        harness.settle(100, 61, 60, 500);
        vm.expectRevert(ServiceAccounting.InvalidAccountingInput.selector);
        harness.settle(100, 60, 60, 1001);
        ServiceAccounting.Settlement memory result = harness.settle(1, 59, 60, 1000);
        assertEq(result.buyerRefund, 1);
        assertEq(result.grossEarned, 0);
        result = harness.settle(1, 60, 60, 1000);
        assertEq(result.managerPayment, 1);
        assertEq(result.platformFee, 0);
    }
}
