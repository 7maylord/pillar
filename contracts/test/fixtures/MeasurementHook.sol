// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CompatibilityHook} from "./CompatibilityHook.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {DepthMath} from "../../src/libraries/DepthMath.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";

/// @dev M1 fixture wires the actual registry/math libraries into real core callbacks. No service clock yet.
contract MeasurementHook is CompatibilityHook {
    using PositionRegistry for PositionRegistry.State;
    using StateLibrary for IPoolManager;

    PositionRegistry.State private registry;
    uint160 public immutable lowerMultiplier;
    uint160 public immutable upperMultiplier;

    constructor(
        IPoolManager manager,
        address bootstrapper_,
        Currency c0,
        Currency c1,
        uint24 fee,
        uint160 price,
        uint16 bps
    ) CompatibilityHook(manager, bootstrapper_, c0, c1, fee, price) {
        DepthMath.Multipliers memory ratio = DepthMath.multipliers(bps);
        lowerMultiplier = ratio.lower;
        upperMultiplier = ratio.upper;
    }

    function getDepth() external view returns (DepthMath.Depth memory) {
        (uint160 price,,,) = poolManager.getSlot0(poolId);
        return DepthMath.measure(price, DepthMath.Multipliers(lowerMultiplier, upperMultiplier), registry.ranges());
    }

    function getPositions() external view returns (PositionRegistry.Position[3] memory) {
        return registry.positions;
    }

    function _beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata data
    ) internal override returns (bytes4 selector) {
        selector = super._beforeAddLiquidity(sender, key, params, data);
        registry.validate(params, key.tickSpacing);
    }

    function _beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata data
    ) internal override returns (bytes4 selector) {
        selector = super._beforeRemoveLiquidity(sender, key, params, data);
        registry.validate(params, key.tickSpacing);
    }

    function _afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta fees,
        bytes calldata data
    ) internal override returns (bytes4 selector, BalanceDelta hookDelta) {
        (selector, hookDelta) = super._afterAddLiquidity(sender, key, params, delta, fees, data);
        registry.refresh(poolManager, poolId, sender, params);
    }

    function _afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta delta,
        BalanceDelta fees,
        bytes calldata data
    ) internal override returns (bytes4 selector, BalanceDelta hookDelta) {
        (selector, hookDelta) = super._afterRemoveLiquidity(sender, key, params, delta, fees, data);
        registry.refresh(poolManager, poolId, sender, params);
    }
}
