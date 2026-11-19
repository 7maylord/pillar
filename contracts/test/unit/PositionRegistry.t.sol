// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";

contract RegistryValidationHarness {
    using PositionRegistry for PositionRegistry.State;
    PositionRegistry.State private registry;

    function validate(ModifyLiquidityParams calldata params, int24 spacing) external view {
        registry.validate(params, spacing);
    }
}

contract PositionRegistryTest is Test {
    RegistryValidationHarness harness = new RegistryValidationHarness();

    function test_T06_UnsupportedSpacingRejectsBeforeModulo() public {
        ModifyLiquidityParams memory params = ModifyLiquidityParams(-60, 60, 1, PositionRegistry.saltFor(-60, 60));
        vm.expectRevert(PositionRegistry.InvalidRange.selector);
        harness.validate(params, 0);
        vm.expectRevert(PositionRegistry.InvalidRange.selector);
        harness.validate(params, -1);
        vm.expectRevert(PositionRegistry.InvalidRange.selector);
        harness.validate(params, 32768);
    }

    function test_T06_DeltaOutsideCoreInt128DomainRejected() public {
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams(-60, 60, int256(type(int128).max) + 1, PositionRegistry.saltFor(-60, 60));
        vm.expectRevert(PositionRegistry.InvalidLiquidity.selector);
        harness.validate(params, 60);
    }

    function testFuzz_T09_RegistryLimitsKeepAllThreePositionSumsSafe(uint16 rawSpacing) public view {
        int24 spacing = int24(int256(bound(rawSpacing, 1, 32767)));
        uint128 maxLiquidity = Pool.tickSpacingToMaxLiquidityPerTick(spacing);
        assertLe(uint256(maxLiquidity) * 3, type(uint128).max);
        assertLe(uint256(maxLiquidity), uint256(uint128(type(int128).max)));
        harness.validate(
            ModifyLiquidityParams(
                -spacing, spacing, int256(uint256(maxLiquidity)), PositionRegistry.saltFor(-spacing, spacing)
            ),
            spacing
        );
    }
}
