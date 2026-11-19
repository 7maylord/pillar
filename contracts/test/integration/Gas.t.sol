// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {VaultFixture} from "../fixtures/VaultFixture.sol";
import {MinimalHook} from "../fixtures/MinimalHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";

contract GasTest is VaultFixture {
    uint256 constant INCREMENTAL_SWAP_BUDGET = 200000;

    function _cold(address baseline) private {
        vm.cool(address(core));
        vm.cool(address(token0));
        vm.cool(address(token1));
        vm.cool(address(swaps));
        vm.cool(address(hook));
        vm.cool(address(vault));
        vm.cool(address(escrow));
        vm.cool(baseline);
    }

    function _benchmark(uint256 count, bool transition) private {
        _seed();
        (, bytes32 salt) = HookMiner.find(address(this), 0x2fc0, type(MinimalHook).creationCode, abi.encode(core));
        MinimalHook baseline = new MinimalHook{salt: salt}(core);
        PoolKey memory baselineKey =
            PoolKey(key.currency0, key.currency1, key.fee, key.tickSpacing, IHooks(address(baseline)));
        core.initialize(baselineKey, PRICE);
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(core);
        token0.approve(address(router), type(uint256).max);
        token1.approve(address(router), type(uint256).max);
        for (uint256 i; i < count; ++i) {
            int24 width = int24(int256((i + 1) * 120));
            if (i != 0) vault.addLiquidity(-width, width, 1e18);
            router.modifyLiquidity(baselineKey, ModifyLiquidityParams(-width, width, 1e18, bytes32(0)), "");
        }
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
        vm.warp(1600);
        int24 limit = transition ? int24(-420) : int24(-30);
        SwapParams memory params = SwapParams(true, -int256(1e20), TickMath.getSqrtPriceAtTick(limit));
        string memory label = string.concat(count == 1 ? "one_" : "three_", transition ? "transition" : "steady");
        _cold(address(baseline));
        swaps.swap(baselineKey, params, PoolSwapTest.TestSettings(false, false), "");
        uint256 base = vm.snapshotGasLastCall("swap_baseline", label);
        _cold(address(baseline));
        swaps.swap(key, params, PoolSwapTest.TestSettings(false, false), "");
        uint256 actual = vm.snapshotGasLastCall("swap_pillar", label);
        vm.snapshotValue("swap_incremental", label, actual - base);
        assertLe(actual - base, INCREMENTAL_SWAP_BUDGET);
    }

    function test_GasSwapOneSteady() public {
        _benchmark(1, false);
    }

    function test_GasSwapOneTransition() public {
        _benchmark(1, true);
    }

    function test_GasSwapThreeSteady() public {
        _benchmark(3, false);
    }

    function test_GasSwapThreeTransition() public {
        _benchmark(3, true);
    }

    function test_GasLifecycle() public {
        vault.deposit(1e20, 1e20);
        _cold(address(this));
        vault.addLiquidity(-120, 120, 1e18);
        vm.snapshotGasLastCall("operations", "add");
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        _cold(address(this));
        escrow.activate();
        vm.snapshotGasLastCall("operations", "activate");
        vm.warp(1600);
        _cold(address(this));
        hook.checkpoint();
        vm.snapshotGasLastCall("operations", "checkpoint");
        PillarVault.Target[] memory targets = new PillarVault.Target[](1);
        targets[0] = PillarVault.Target(-240, 240, 1e18);
        PillarVault.RebalancePlan memory plan = PillarVault.RebalancePlan(0, 1660, 0, 0, targets, 1e20, 1e20, 0, 0);
        _cold(address(this));
        vault.rebalance(plan);
        vm.snapshotGasLastCall("operations", "repair");
        vm.warp(4600);
        _cold(address(this));
        escrow.finalize();
        vm.snapshotGasLastCall("operations", "finalize");
        _cold(address(this));
        vault.unwind();
        vm.snapshotGasLastCall("operations", "remove");
        _cold(address(this));
        escrow.claimFor(PAYEE);
        vm.snapshotGasLastCall("operations", "claim");
    }
}
