// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {DepthMath} from "../../src/libraries/DepthMath.sol";

contract DepthMathHarness {
    function measure(uint160 price, uint16 bps, DepthMath.Range[3] memory ranges)
        external
        pure
        returns (DepthMath.Depth memory)
    {
        return DepthMath.measure(price, DepthMath.multipliers(bps), ranges);
    }
}

contract DepthMathTest is Test {
    uint160 constant Q96 = uint160(1 << 96);
    DepthMathHarness harness = new DepthMathHarness();

    function test_T07_T08_T09_T32_IndependentReferenceVectors() public view {
        string memory json = vm.readFile("test/fixtures/depth-vectors.json");
        uint256 count = vm.parseJsonUint(json, ".count");
        for (uint256 i; i < count; ++i) {
            string memory prefix = string.concat(".vectors[", vm.toString(i), "]");
            string memory label = vm.parseJsonString(json, string.concat(prefix, ".name"));
            uint160 price = uint160(vm.parseJsonUint(json, string.concat(prefix, ".price")));
            uint16 bps = uint16(vm.parseJsonUint(json, string.concat(prefix, ".bps")));
            DepthMath.Range[3] memory ranges;
            for (uint256 j; j < 3; ++j) {
                string memory slot = string.concat(prefix, ".ranges[", vm.toString(j), "]");
                ranges[j] = DepthMath.Range(
                    uint160(vm.parseJsonUint(json, string.concat(slot, "[0]"))),
                    uint160(vm.parseJsonUint(json, string.concat(slot, "[1]"))),
                    uint128(vm.parseJsonUint(json, string.concat(slot, "[2]")))
                );
            }
            DepthMath.Multipliers memory ratio = DepthMath.multipliers(bps);
            assertEq(ratio.lower, vm.parseJsonUint(json, string.concat(prefix, ".lowerMultiplier")), label);
            assertEq(ratio.upper, vm.parseJsonUint(json, string.concat(prefix, ".upperMultiplier")), label);
            (uint160 lower, uint160 upper) = DepthMath.priceBounds(price, ratio);
            assertEq(lower, vm.parseJsonUint(json, string.concat(prefix, ".lower")), label);
            assertEq(upper, vm.parseJsonUint(json, string.concat(prefix, ".upper")), label);
            DepthMath.Depth memory result = DepthMath.measure(price, ratio, ranges);
            assertEq(result.capacity0, vm.parseJsonUint(json, string.concat(prefix, ".capacity0")), label);
            assertEq(result.capacity1, vm.parseJsonUint(json, string.concat(prefix, ".capacity1")), label);
            assertEq(result.stop0, vm.parseJsonUint(json, string.concat(prefix, ".stop0")), label);
            assertEq(result.stop1, vm.parseJsonUint(json, string.concat(prefix, ".stop1")), label);
        }
    }

    function test_T09_AllPriceBoundsRoundInward() public pure {
        for (uint16 bps = 1; bps <= 1000; ++bps) {
            DepthMath.Multipliers memory ratio = DepthMath.multipliers(bps);
            uint256 down = uint256(ratio.lower);
            uint256 up = uint256(ratio.upper);
            uint256 exactDown = (1 << 192) * (10000 - uint256(bps));
            uint256 exactUp = (1 << 192) * (10000 + uint256(bps));
            assertGe(down * down * 10000, exactDown);
            assertLt((down - 1) * (down - 1) * 10000, exactDown);
            assertLe(up * up * 10000, exactUp);
            assertGt((up + 1) * (up + 1) * 10000, exactUp);
        }
    }

    function testFuzz_T09_BoundsAndPermutation(uint160 rawPrice, uint16 rawBps, uint128 liquidity) public pure {
        uint160 price = uint160(bound(rawPrice, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        uint16 bps = uint16(bound(rawBps, 1, 1000));
        DepthMath.Multipliers memory ratio = DepthMath.multipliers(bps);
        (uint160 lower, uint160 upper) = DepthMath.priceBounds(price, ratio);
        assertLe(lower, price);
        assertGe(upper, price);
        assertGe(lower, TickMath.MIN_SQRT_PRICE);
        assertLt(upper, TickMath.MAX_SQRT_PRICE);
        DepthMath.Range[3] memory ranges;
        ranges[0] = DepthMath.Range(TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE, liquidity / 3);
        ranges[2] = DepthMath.Range(TickMath.MIN_SQRT_PRICE, price, liquidity / 3);
        if (price == TickMath.MIN_SQRT_PRICE) ranges[2].liquidity = 0;
        DepthMath.Depth memory first = DepthMath.measure(price, ratio, ranges);
        (ranges[0], ranges[2]) = (ranges[2], ranges[0]);
        DepthMath.Depth memory second = DepthMath.measure(price, ratio, ranges);
        assertEq(first.capacity0, second.capacity0);
        assertEq(first.capacity1, second.capacity1);
    }

    function test_T09_InvalidInputsAndLiquidityOverflowReject() public {
        DepthMath.Range[3] memory ranges;
        vm.expectRevert(DepthMath.InvalidPriceMove.selector);
        harness.measure(Q96, 0, ranges);
        vm.expectRevert(DepthMath.InvalidPriceMove.selector);
        harness.measure(Q96, 1001, ranges);
        vm.expectRevert(DepthMath.InvalidPrice.selector);
        harness.measure(TickMath.MIN_SQRT_PRICE - 1, 100, ranges);
        vm.expectRevert(DepthMath.InvalidPrice.selector);
        harness.measure(TickMath.MAX_SQRT_PRICE, 100, ranges);
        ranges[0] = DepthMath.Range(Q96, Q96, 1);
        vm.expectRevert(DepthMath.InvalidRange.selector);
        harness.measure(Q96, 100, ranges);
        ranges[0] = DepthMath.Range(TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE, type(uint128).max);
        ranges[1] = ranges[0];
        vm.expectRevert(SafeCast.SafeCastOverflow.selector);
        harness.measure(Q96, 100, ranges);
    }
}
