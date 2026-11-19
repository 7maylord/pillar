// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";

/// @dev M0 compatibility fixture only. Counters prove callback dispatch; no service accounting or fund custody.
contract CompatibilityHook is BaseHook {
    using PoolIdLibrary for PoolKey;

    uint160 public constant FLAGS = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG;

    address public immutable bootstrapper;
    PoolId public immutable poolId;
    uint160 public immutable initialSqrtPriceX96;
    address public liquidityCaller;
    mapping(bytes4 selector => uint256 count) public calls;

    error Unauthorized();
    error InvalidPoolId();
    error Unbound();
    error AlreadyBound();
    error InvalidInitialPrice();

    constructor(
        IPoolManager manager,
        address bootstrapper_,
        Currency currency0,
        Currency currency1,
        uint24 fee,
        uint160 price
    ) BaseHook(manager) {
        bootstrapper = bootstrapper_;
        initialSqrtPriceX96 = price;
        poolId = PoolKey(currency0, currency1, fee, 60, IHooks(address(this))).toId();
    }

    function bind(address caller) external {
        if (msg.sender != bootstrapper || caller == address(0)) revert Unauthorized();
        if (liquidityCaller != address(0)) revert AlreadyBound();
        liquidityCaller = caller;
    }

    function getHookPermissions() public pure override returns (Hooks.Permissions memory permissions) {
        permissions.beforeInitialize = true;
        permissions.beforeAddLiquidity = true;
        permissions.afterAddLiquidity = true;
        permissions.beforeRemoveLiquidity = true;
        permissions.afterRemoveLiquidity = true;
        permissions.beforeSwap = true;
        permissions.afterSwap = true;
    }

    function _record(PoolKey calldata key, bytes4 selector) private {
        if (PoolId.unwrap(key.toId()) != PoolId.unwrap(poolId)) revert InvalidPoolId();
        ++calls[selector];
    }

    function _recordLiquidity(address sender, PoolKey calldata key, bytes4 selector) private {
        if (sender != liquidityCaller) revert Unauthorized();
        _record(key, selector);
    }

    function _beforeInitialize(address sender, PoolKey calldata key, uint160 price) internal override returns (bytes4) {
        if (liquidityCaller == address(0)) revert Unbound();
        if (sender != bootstrapper) revert Unauthorized();
        if (price != initialSqrtPriceX96) revert InvalidInitialPrice();
        _record(key, IHooks.beforeInitialize.selector);
        return IHooks.beforeInitialize.selector;
    }

    function _beforeAddLiquidity(address sender, PoolKey calldata key, ModifyLiquidityParams calldata, bytes calldata)
        internal
        virtual
        override
        returns (bytes4)
    {
        _recordLiquidity(sender, key, IHooks.beforeAddLiquidity.selector);
        return IHooks.beforeAddLiquidity.selector;
    }

    function _afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal virtual override returns (bytes4, BalanceDelta) {
        _recordLiquidity(sender, key, IHooks.afterAddLiquidity.selector);
        return (IHooks.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function _beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) internal virtual override returns (bytes4) {
        _recordLiquidity(sender, key, IHooks.beforeRemoveLiquidity.selector);
        return IHooks.beforeRemoveLiquidity.selector;
    }

    function _afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) internal virtual override returns (bytes4, BalanceDelta) {
        _recordLiquidity(sender, key, IHooks.afterRemoveLiquidity.selector);
        return (IHooks.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function _beforeSwap(address, PoolKey calldata key, SwapParams calldata, bytes calldata)
        internal
        override
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _record(key, IHooks.beforeSwap.selector);
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    function _afterSwap(address, PoolKey calldata key, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        override
        returns (bytes4, int128)
    {
        _record(key, IHooks.afterSwap.selector);
        return (IHooks.afterSwap.selector, 0);
    }
}
