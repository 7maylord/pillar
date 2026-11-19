// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {MeasurementHook} from "../fixtures/MeasurementHook.sol";
import {CompatibilityHook} from "../fixtures/CompatibilityHook.sol";
import {DepthMath} from "../../src/libraries/DepthMath.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";

contract MeasurementToken is ERC20 {
    uint8 private immutable precision;

    constructor(uint8 decimals_) ERC20(decimals_ == 6 ? "Mock USDC" : "Mock WETH", decimals_ == 6 ? "USDC" : "WETH") {
        precision = decimals_;
        _mint(msg.sender, 1e70);
    }

    function decimals() public view override returns (uint8) {
        return precision;
    }
}

contract MeasurementTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 constant Q96 = uint160(1 << 96);
    IPoolManager manager;
    PoolModifyLiquidityTest liquidityRouter;
    PoolSwapTest swapRouter;
    MeasurementHook hook;
    PoolKey key;

    function setUp() public {
        manager = IPoolManager(address(new PoolManager(address(this))));
        liquidityRouter = new PoolModifyLiquidityTest(manager);
        swapRouter = new PoolSwapTest(manager);
        _deploy(0, Q96, 1000, false);
    }

    function _deploy(uint24 fee, uint160 price, uint16 bps, bool token0IsUSDC) internal {
        (Currency c0, Currency c1) = _deployTokens(token0IsUSDC);
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_ADD_LIQUIDITY_FLAG
            | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG | Hooks.BEFORE_SWAP_FLAG
            | Hooks.AFTER_SWAP_FLAG;
        bytes memory args = abi.encode(manager, address(this), c0, c1, fee, price, bps);
        (, bytes32 salt) = HookMiner.find(address(this), flags, type(MeasurementHook).creationCode, args);
        hook = new MeasurementHook{salt: salt}(manager, address(this), c0, c1, fee, price, bps);
        hook.bind(address(liquidityRouter));
        key = PoolKey(c0, c1, fee, 60, IHooks(address(hook)));
        manager.initialize(key, price);
    }

    function _deployTokens(bool token0IsUSDC) internal returns (Currency c0, Currency c1) {
        uint64 nonce = vm.getNonce(address(this));
        bool firstIs0 =
            vm.computeCreateAddress(address(this), nonce) < vm.computeCreateAddress(address(this), nonce + 1);
        MeasurementToken a = new MeasurementToken(firstIs0 == token0IsUSDC ? 6 : 18);
        MeasurementToken b = new MeasurementToken(firstIs0 == token0IsUSDC ? 18 : 6);
        (c0, c1) = address(a) < address(b)
            ? (Currency.wrap(address(a)), Currency.wrap(address(b)))
            : (Currency.wrap(address(b)), Currency.wrap(address(a)));
        a.approve(address(liquidityRouter), type(uint256).max);
        b.approve(address(liquidityRouter), type(uint256).max);
        a.approve(address(swapRouter), type(uint256).max);
        b.approve(address(swapRouter), type(uint256).max);
    }

    function _modify(int24 lower, int24 upper, int256 delta) internal {
        liquidityRouter.modifyLiquidity(
            key, ModifyLiquidityParams(lower, upper, delta, PositionRegistry.saltFor(lower, upper)), ""
        );
    }

    function _expectRegistryError(bytes4 callback, bytes4 reason) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook),
                callback,
                abi.encodeWithSelector(reason),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
    }

    function _assertRegistry() internal view returns (uint256 count) {
        PositionRegistry.Position[3] memory positions = hook.getPositions();
        for (uint256 i; i < 3; ++i) {
            PositionRegistry.Position memory p = positions[i];
            if (p.range.liquidity == 0) continue;
            ++count;
            (uint128 actual,,) = manager.getPositionInfo(
                key.toId(),
                address(liquidityRouter),
                p.tickLower,
                p.tickUpper,
                PositionRegistry.saltFor(p.tickLower, p.tickUpper)
            );
            assertEq(p.range.liquidity, actual);
            assertEq(p.range.lower, TickMath.getSqrtPriceAtTick(p.tickLower));
            assertEq(p.range.upper, TickMath.getSqrtPriceAtTick(p.tickUpper));
        }
    }

    function _swap(bool zeroForOne, uint160 limit) internal returns (uint256 input) {
        BalanceDelta delta = swapRouter.swap(
            key, SwapParams(zeroForOne, -int256(1 << 120), limit), PoolSwapTest.TestSettings(false, false), ""
        );
        input = uint256(-int256(zeroForOne ? delta.amount0() : delta.amount1()));
        (uint160 end,,,) = manager.getSlot0(key.toId());
        assertEq(end, limit, "swap must reach the measured stop");
    }

    function _compareBoth() internal {
        DepthMath.Depth memory depth = hook.getDepth();
        (uint160 price,,,) = manager.getSlot0(key.toId());
        uint256 snapshot = vm.snapshotState();
        if (depth.stop0 != price) {
            uint256 net0 = _swap(true, depth.stop0);
            assertGe(net0, depth.capacity0, "capacity0 overstates core input");
            // <=7 metric segments + <=8 core steps (one extra bitmap-word boundary); floor/ceil difference <15.
            assertLe(net0 - depth.capacity0, 14, "unexplained token0 rounding gap");
            _assertRegistry();
        } else {
            assertEq(depth.capacity0, 0);
        }
        assertTrue(vm.revertToState(snapshot));
        if (depth.stop1 != price) {
            uint256 net1 = _swap(false, depth.stop1);
            assertGe(net1, depth.capacity1, "capacity1 overstates core input");
            assertLe(net1 - depth.capacity1, 14, "unexplained token1 rounding gap");
            _assertRegistry();
        } else {
            assertEq(depth.capacity1, 0);
        }
        assertTrue(vm.revertToState(snapshot));
    }

    function test_T06_RegistryBoundPartialRemovalFeeCollectionAndSlotReuse() public {
        _modify(-120, 120, 1e18);
        _modify(-60, 180, 2e18);
        _modify(-180, 60, 3e18);
        assertEq(_assertRegistry(), 3);
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.TooManyPositions.selector);
        _modify(-240, 240, 1e18);
        _modify(-120, 120, 1e18); // Existing range modifies the same position, even when full.
        assertEq(_assertRegistry(), 3);
        _modify(-120, 120, -1e18);
        _modify(-120, 120, 0); // A fee poke is not a withdrawal.
        assertEq(_assertRegistry(), 3);
        _modify(-120, 120, -1e18);
        assertEq(_assertRegistry(), 2);
        _modify(-240, 240, 1e18);
        assertEq(_assertRegistry(), 3);
        _compareBoth();
    }

    function test_T06_InvalidRangesSaltAndLiquidityRejectBeforeMutation() public {
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.InvalidRange.selector);
        _modify(-61, 120, 1);
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.InvalidRange.selector);
        _modify(120, 120, 1);
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.InvalidRange.selector);
        _modify(-887280, 120, 1);
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.WrongSalt.selector);
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, 1, bytes32(0)), "");
        _expectRegistryError(IHooks.beforeRemoveLiquidity.selector, PositionRegistry.UnknownPosition.selector);
        _modify(-120, 120, 0);
        _expectRegistryError(IHooks.beforeAddLiquidity.selector, PositionRegistry.InvalidLiquidity.selector);
        _modify(-120, 120, int256(uint256(Pool.tickSpacingToMaxLiquidityPerTick(60))) + 1);
        _modify(-120, 120, 1e18);
        _expectRegistryError(IHooks.beforeRemoveLiquidity.selector, PositionRegistry.InvalidLiquidity.selector);
        _modify(-120, 120, -1e18 - 1);
        assertEq(_assertRegistry(), 1);
    }

    function test_T06_FeesAndIdleTokensDoNotBecomeDepth() public {
        _deploy(3000, Q96, 100, false);
        _modify(-600, 600, 1e18);
        DepthMath.Depth memory depth = hook.getDepth();
        _swap(true, depth.stop0);
        DepthMath.Depth memory beforePoke = hook.getDepth();
        _modify(-600, 600, 0);
        ERC20(Currency.unwrap(key.currency0)).transfer(address(liquidityRouter), 1e25);
        DepthMath.Depth memory afterPoke = hook.getDepth();
        assertEq(beforePoke.capacity0, afterPoke.capacity0);
        assertEq(beforePoke.capacity1, afterPoke.capacity1);
        assertEq(_assertRegistry(), 1);
    }

    function test_T09_ThreePositionsAtCoreLiquidityLimit() public {
        uint128 maxLiquidity = Pool.tickSpacingToMaxLiquidityPerTick(60);
        _modify(-60, 60, int256(uint256(maxLiquidity)));
        _modify(-120, 120, int256(uint256(maxLiquidity)));
        _modify(-180, 180, int256(uint256(maxLiquidity)));
        assertEq(_assertRegistry(), 3);
        _compareBoth();
    }

    function test_T08_T10_OverlapAndContiguousAdjacentRanges() public {
        _modify(-120, 120, 1e18);
        _modify(-60, 180, 2e18);
        _modify(180, 300, 3e18);
        _compareBoth();
    }

    function test_T08_T10_ExactEndpointsUseDirectionalLiquidity() public {
        _modify(-60, 0, 1e18);
        _modify(0, 60, 2e18);
        DepthMath.Depth memory d = hook.getDepth();
        assertGt(d.capacity0, 0);
        assertGt(d.capacity1, d.capacity0);
        _compareBoth();
    }

    function test_T08_T10_FirstGapStopsMeasurementEvenThoughCoreCanCrossIt() public {
        _modify(-60, 60, 1e18);
        _modify(120, 180, 2e18);
        _modify(-180, -120, 3e18);
        DepthMath.Depth memory d = hook.getDepth();
        assertEq(d.stop0, TickMath.getSqrtPriceAtTick(-60));
        assertEq(d.stop1, TickMath.getSqrtPriceAtTick(60));
        _compareBoth();
        assertGt(_swap(false, TickMath.getSqrtPriceAtTick(180)), d.capacity1);
    }

    function test_T08_GapAtCurrentPriceAndOneSidedCoverage() public {
        _modify(60, 120, 1e18);
        _modify(-120, -60, 1e18);
        DepthMath.Depth memory d = hook.getDepth();
        assertEq(d.capacity0, 0);
        assertEq(d.capacity1, 0);
        _modify(-120, -60, -1e18);
        _modify(-120, 0, 1e18);
        d = hook.getDepth();
        assertGt(d.capacity0, 0);
        assertEq(d.capacity1, 0);
        _compareBoth();
    }

    function test_T10_FeesAreExcludedFromMetric() public {
        _deploy(0, Q96, 100, false);
        _modify(-600, 600, 1e18);
        DepthMath.Depth memory noFee = hook.getDepth();
        uint256 net = _swap(true, noFee.stop0);
        _deploy(3000, Q96, 100, false);
        _modify(-600, 600, 1e18);
        DepthMath.Depth memory withFee = hook.getDepth();
        assertEq(withFee.capacity0, noFee.capacity0);
        assertEq(withFee.capacity1, noFee.capacity1);
        uint256 snapshot = vm.snapshotState();
        uint256 gross = _swap(true, withFee.stop0);
        // This fixture has one positive-width swap step; the fee is ceil(net * fee / (1e6-fee)).
        assertEq(gross, net + Math.ceilDiv(net * 3000, 997000));
        assertGt(gross, withFee.capacity0);
        assertTrue(vm.revertToState(snapshot));
        manager.setProtocolFeeController(address(this));
        manager.setProtocolFee(key, uint24(500 | (500 << 12)));
        DepthMath.Depth memory withProtocolFee = hook.getDepth();
        assertEq(withProtocolFee.capacity0, noFee.capacity0);
        assertEq(withProtocolFee.capacity1, noFee.capacity1);
        // Core combines 500 protocol pips with 3000 LP pips into 3499 total pips.
        uint256 combinedGross = _swap(true, withProtocolFee.stop0);
        assertEq(combinedGross, net + Math.ceilDiv(net * 3499, 996501));
        assertGt(manager.protocolFeesAccrued(key.currency0), 0);
    }

    function test_T07_T10_T32_WethUsdcAndReversedSortedAddresses() public {
        uint160 forwardPrice = uint160(Math.sqrt((uint256(1) << 192) * 3 / 1e9));
        _deploy(0, forwardPrice, 100, false);
        _modify(-196800, -195600, 4e16);
        DepthMath.Depth memory forward = hook.getDepth();
        assertEq(ERC20(Currency.unwrap(key.currency0)).decimals(), 18);
        assertEq(ERC20(Currency.unwrap(key.currency1)).decimals(), 6);
        assertGe(forward.capacity0, 3e18);
        assertGe(forward.capacity1, 10000e6);
        _compareBoth();
        uint160 reversePrice = uint160(Math.sqrt((uint256(1) << 192) * 1e9 / 3));
        _deploy(0, reversePrice, 100, true);
        _modify(195600, 196800, 4e16);
        DepthMath.Depth memory reverse = hook.getDepth();
        assertEq(ERC20(Currency.unwrap(key.currency0)).decimals(), 6);
        assertEq(ERC20(Currency.unwrap(key.currency1)).decimals(), 18);
        assertGe(reverse.capacity0, 10000e6);
        assertGe(reverse.capacity1, 3e18);
        // Symmetric canonical percentage bounds are not symmetric after reciprocation.
        assertGt(reverse.capacity0, forward.capacity1);
        assertLt(reverse.capacity1, forward.capacity0);
        _compareBoth();
    }

    function testFuzz_T06_T10_RealCoreConservatism(uint128 rawLiquidity, int24 rawLower, int24 rawUpper) public {
        uint128 liquidity = uint128(bound(rawLiquidity, 1e8, 1e24));
        int24 lower = int24(bound(int256(rawLower), -19, 0)) * 60;
        int24 upper = int24(bound(int256(rawUpper), 1, 19)) * 60;
        _modify(-1200, 1200, int256(uint256(liquidity)));
        _modify(lower, upper, int256(uint256(liquidity / 2)));
        _modify(upper, 1800, int256(uint256(liquidity / 3)));
        assertEq(_assertRegistry(), 3);
        _compareBoth();
    }
}
