// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {CurrencySettler} from "@uniswap/v4-core/test/utils/CurrencySettler.sol";
import {CompatibilityHook} from "./CompatibilityHook.sol";

/// @dev Intentionally unsafe test fixture: demonstrates core skipping the initiating hook's callbacks.
contract SelfCallingHook is CompatibilityHook, IUnlockCallback {
    using CurrencySettler for Currency;

    constructor(IPoolManager manager, address bootstrapper_, Currency currency0, Currency currency1, uint160 price)
        CompatibilityHook(manager, bootstrapper_, currency0, currency1, 3000, price)
    {}

    function modify(PoolKey calldata key, ModifyLiquidityParams calldata params) external {
        require(msg.sender == bootstrapper);
        poolManager.unlock(abi.encode(key, params));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(poolManager));
        (PoolKey memory key, ModifyLiquidityParams memory params) = abi.decode(data, (PoolKey, ModifyLiquidityParams));
        (BalanceDelta delta,) = poolManager.modifyLiquidity(key, params, "");
        _settle(key.currency0, delta.amount0());
        _settle(key.currency1, delta.amount1());
        return "";
    }

    function _settle(Currency currency, int128 delta) private {
        if (delta < 0) currency.settle(poolManager, address(this), uint256(-int256(delta)), false);
        if (delta > 0) currency.take(poolManager, address(this), uint128(delta), false);
    }
}
