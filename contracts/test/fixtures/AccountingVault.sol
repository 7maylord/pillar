// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {CurrencySettler} from "@uniswap/v4-core/test/utils/CurrencySettler.sol";

/// @dev Test-only router/position owner. Pays from the test manager; does NOT implement M3 capital withdrawal locks.
contract AccountingVault is IUnlockCallback {
    using CurrencySettler for Currency;
    IPoolManager public immutable poolManager;
    address public immutable hook;
    address public immutable manager;
    address public escrow;
    bool public operationInProgress;
    bytes32 private pending;

    constructor(IPoolManager manager_, address hook_) {
        poolManager = manager_;
        hook = hook_;
        manager = msg.sender;
    }

    function bindEscrow(address escrow_) external {
        require(msg.sender == manager && escrow == address(0));
        escrow = escrow_;
    }

    function modify(PoolKey memory key, ModifyLiquidityParams memory params) external {
        require(msg.sender == manager && !operationInProgress);
        operationInProgress = true;
        bytes memory data = abi.encode(key, params);
        pending = keccak256(data);
        poolManager.unlock(data);
        pending = bytes32(0);
        operationInProgress = false;
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(poolManager) && operationInProgress && pending == keccak256(data));
        (PoolKey memory key, ModifyLiquidityParams memory params) = abi.decode(data, (PoolKey, ModifyLiquidityParams));
        (BalanceDelta delta,) = poolManager.modifyLiquidity(key, params, "");
        _settle(key.currency0, delta.amount0());
        _settle(key.currency1, delta.amount1());
        return "";
    }

    function _settle(Currency currency, int128 delta) private {
        if (delta < 0) currency.settle(poolManager, manager, uint256(-int256(delta)), false);
        if (delta > 0) currency.take(poolManager, manager, uint128(delta), false);
    }

    function probeBusy(address target, bytes calldata data) external returns (bool success, bytes memory result) {
        require(msg.sender == manager && !operationInProgress);
        operationInProgress = true;
        (success, result) = target.call(data);
        operationInProgress = false;
    }
}
