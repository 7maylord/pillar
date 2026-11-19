// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {CompatibilityHook} from "../fixtures/CompatibilityHook.sol";

contract CompatibilityToken is ERC20 {
    constructor() ERC20("Compatibility token", "TEST") {
        _mint(msg.sender, 1e30);
    }
}

contract CompatibilityTest is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 constant PRICE = uint160(1 << 96);
    uint160 constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG;
    IPoolManager manager;
    PoolModifyLiquidityTest liquidityRouter;
    PoolSwapTest swapRouter;
    CompatibilityHook hook;
    PoolKey key;

    function setUp() public {
        manager = IPoolManager(address(new PoolManager(address(this))));
        liquidityRouter = new PoolModifyLiquidityTest(manager);
        swapRouter = new PoolSwapTest(manager);
        CompatibilityToken a = new CompatibilityToken();
        CompatibilityToken b = new CompatibilityToken();
        (Currency c0, Currency c1) = address(a) < address(b)
            ? (Currency.wrap(address(a)), Currency.wrap(address(b)))
            : (Currency.wrap(address(b)), Currency.wrap(address(a)));
        bytes memory arguments = abi.encode(manager, address(this), c0, c1, uint24(3000), PRICE);
        (address expected, bytes32 salt) =
            HookMiner.find(address(this), FLAGS, type(CompatibilityHook).creationCode, arguments);
        hook = new CompatibilityHook{salt: salt}(manager, address(this), c0, c1, 3000, PRICE);
        assertEq(address(hook), expected);
        key = PoolKey(c0, c1, 3000, 60, IHooks(address(hook)));
        a.approve(address(liquidityRouter), type(uint256).max);
        b.approve(address(liquidityRouter), type(uint256).max);
        a.approve(address(swapRouter), type(uint256).max);
        b.approve(address(swapRouter), type(uint256).max);
    }

    function _initialize() internal {
        hook.bind(address(liquidityRouter));
        manager.initialize(key, PRICE);
    }

    function _expectHookError(bytes4 callback, bytes4 reason) internal {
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

    function test_T01_RealCoreDispatchesAllSevenCallbacks() public {
        _initialize();
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, 1e18, bytes32(0)), "");
        BalanceDelta delta = swapRouter.swap(
            key, SwapParams(true, -1e12, PRICE - PRICE / 1000), PoolSwapTest.TestSettings(false, false), ""
        );
        assertLt(delta.amount0(), 0);
        assertGt(delta.amount1(), 0);
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, -1e18, bytes32(0)), "");
        bytes4[7] memory selectors = _selectors();
        for (uint256 i; i < selectors.length; ++i) {
            assertEq(hook.calls(selectors[i]), 1);
        }
        (uint128 liquidity,,) = manager.getPositionInfo(key.toId(), address(liquidityRouter), -120, 120, bytes32(0));
        assertEq(liquidity, 0);
    }

    function test_T01_ZeroDeltaDispatchesRemoveCallbacks() public {
        _initialize();
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, 1e18, bytes32(0)), "");
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, 0, bytes32(0)), "");
        assertEq(hook.calls(IHooks.beforeRemoveLiquidity.selector), 1);
        assertEq(hook.calls(IHooks.afterRemoveLiquidity.selector), 1);
        (uint128 liquidity,,) = manager.getPositionInfo(key.toId(), address(liquidityRouter), -120, 120, bytes32(0));
        assertEq(liquidity, 1e18);
    }

    function test_T01_ExactOutputSwapWorksInBothDirections() public {
        _initialize();
        liquidityRouter.modifyLiquidity(key, ModifyLiquidityParams(-120, 120, 1e18, bytes32(0)), "");
        BalanceDelta sell0 = swapRouter.swap(
            key, SwapParams(true, 1e12, PRICE - PRICE / 1000), PoolSwapTest.TestSettings(false, false), ""
        );
        assertEq(sell0.amount1(), 1e12);
        assertLt(sell0.amount0(), 0);
        BalanceDelta sell1 = swapRouter.swap(
            key, SwapParams(false, 1e12, PRICE + PRICE / 1000), PoolSwapTest.TestSettings(false, false), ""
        );
        assertEq(sell1.amount0(), 1e12);
        assertLt(sell1.amount1(), 0);
        assertEq(hook.calls(IHooks.beforeSwap.selector), 2);
        assertEq(hook.calls(IHooks.afterSwap.selector), 2);
    }

    function test_T02_MinedAddressMatchesExactlySevenFlags() public view {
        assertEq(FLAGS, 0x2fc0);
        assertEq(uint160(address(hook)) & Hooks.ALL_HOOK_MASK, FLAGS);
        assertEq(PoolId.unwrap(key.toId()), PoolId.unwrap(hook.poolId()));
        Hooks.validateHookPermissions(IHooks(address(hook)), hook.getHookPermissions());
    }

    function test_T02_WrongAddressFlagsRejectDeployment() public {
        bytes memory code = abi.encodePacked(
            type(CompatibilityHook).creationCode,
            abi.encode(manager, address(this), key.currency0, key.currency1, uint24(3000), PRICE)
        );
        uint256 salt;
        address predicted = HookMiner.computeAddress(address(this), salt, code);
        while (uint160(predicted) & Hooks.ALL_HOOK_MASK == FLAGS) {
            predicted = HookMiner.computeAddress(address(this), ++salt, code);
        }
        vm.expectRevert(abi.encodeWithSelector(Hooks.HookAddressNotValid.selector, predicted));
        new CompatibilityHook{salt: bytes32(salt)}(manager, address(this), key.currency0, key.currency1, 3000, PRICE);
    }

    function test_T03_InitializationRequiresBinding() public {
        _expectHookError(IHooks.beforeInitialize.selector, CompatibilityHook.Unbound.selector);
        manager.initialize(key, PRICE);
    }

    function test_T03_BindingIsAuthorizedAndOneTime() public {
        vm.prank(address(0xbeef));
        vm.expectRevert(CompatibilityHook.Unauthorized.selector);
        hook.bind(address(liquidityRouter));
        vm.expectRevert(CompatibilityHook.Unauthorized.selector);
        hook.bind(address(0));
        hook.bind(address(liquidityRouter));
        vm.expectRevert(CompatibilityHook.AlreadyBound.selector);
        hook.bind(address(swapRouter));
    }

    function test_T03_WrongInitializerRejected() public {
        hook.bind(address(liquidityRouter));
        _expectHookError(IHooks.beforeInitialize.selector, CompatibilityHook.Unauthorized.selector);
        vm.prank(address(0xbeef));
        manager.initialize(key, PRICE);
    }

    function test_T03_WrongKeyRejected() public {
        hook.bind(address(liquidityRouter));
        key.fee = 500;
        _expectHookError(IHooks.beforeInitialize.selector, CompatibilityHook.InvalidPoolId.selector);
        manager.initialize(key, PRICE);
    }

    function test_T03_WrongInitialPriceRejected() public {
        hook.bind(address(liquidityRouter));
        _expectHookError(IHooks.beforeInitialize.selector, CompatibilityHook.InvalidInitialPrice.selector);
        manager.initialize(key, PRICE + 1);
    }

    function test_T04_AllEnabledCallbacksRejectDirectCallers() public {
        hook.bind(address(liquidityRouter));
        bytes[] memory payloads = _payloads(key);
        for (uint256 i; i < payloads.length; ++i) {
            (bool success, bytes memory reason) = address(hook).call(payloads[i]);
            assertFalse(success);
            assertEq(reason, abi.encodeWithSelector(BaseHook.NotPoolManager.selector));
        }
    }

    function test_T04_AllEnabledCallbacksRejectWrongPool() public {
        hook.bind(address(liquidityRouter));
        key.tickSpacing = 120;
        bytes[] memory payloads = _payloads(key);
        for (uint256 i; i < payloads.length; ++i) {
            vm.prank(address(manager));
            (bool success, bytes memory reason) = address(hook).call(payloads[i]);
            assertFalse(success);
            assertEq(reason, abi.encodeWithSelector(CompatibilityHook.InvalidPoolId.selector));
        }
    }

    function test_LiquidityCallerCannotBeSpoofedWithHookData() public {
        _initialize();
        PoolModifyLiquidityTest outsider = new PoolModifyLiquidityTest(manager);
        _expectHookError(IHooks.beforeAddLiquidity.selector, CompatibilityHook.Unauthorized.selector);
        outsider.modifyLiquidity(
            key, ModifyLiquidityParams(-120, 120, 1e18, bytes32(0)), abi.encode(address(liquidityRouter))
        );
    }

    function _selectors() internal pure returns (bytes4[7] memory) {
        return [
            IHooks.beforeInitialize.selector,
            IHooks.beforeAddLiquidity.selector,
            IHooks.afterAddLiquidity.selector,
            IHooks.beforeRemoveLiquidity.selector,
            IHooks.afterRemoveLiquidity.selector,
            IHooks.beforeSwap.selector,
            IHooks.afterSwap.selector
        ];
    }

    function _payloads(PoolKey memory poolKey) internal view returns (bytes[] memory payloads) {
        payloads = new bytes[](7);
        address sender = address(liquidityRouter);
        ModifyLiquidityParams memory modify = ModifyLiquidityParams(-120, 120, 1, bytes32(0));
        SwapParams memory swap = SwapParams(true, -1, PRICE - 1);
        BalanceDelta zero = BalanceDeltaLibrary.ZERO_DELTA;
        payloads[0] = abi.encodeCall(IHooks.beforeInitialize, (address(this), poolKey, PRICE));
        payloads[1] = abi.encodeCall(IHooks.beforeAddLiquidity, (sender, poolKey, modify, ""));
        payloads[2] = abi.encodeCall(IHooks.afterAddLiquidity, (sender, poolKey, modify, zero, zero, ""));
        payloads[3] = abi.encodeCall(IHooks.beforeRemoveLiquidity, (sender, poolKey, modify, ""));
        payloads[4] = abi.encodeCall(IHooks.afterRemoveLiquidity, (sender, poolKey, modify, zero, zero, ""));
        payloads[5] = abi.encodeCall(IHooks.beforeSwap, (address(swapRouter), poolKey, swap, ""));
        payloads[6] = abi.encodeCall(IHooks.afterSwap, (address(swapRouter), poolKey, swap, zero, ""));
    }
}
