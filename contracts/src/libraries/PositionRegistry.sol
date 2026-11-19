// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {Pool} from "@uniswap/v4-core/src/libraries/Pool.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {DepthMath} from "./DepthMath.sol";

/// @dev Used only after the owning hook authenticates PoolManager, PoolId and the bound vault.
library PositionRegistry {
    using StateLibrary for IPoolManager;

    struct Position {
        int24 tickLower;
        int24 tickUpper;
        DepthMath.Range range;
    }

    struct State {
        Position[3] positions;
    }

    error InvalidRange();
    error WrongSalt();
    error TooManyPositions();
    error UnknownPosition();
    error InvalidLiquidity();

    event PositionTracked(int24 tickLower, int24 tickUpper, bytes32 salt, uint128 liquidity);

    function saltFor(int24 lower, int24 upper) internal pure returns (bytes32) {
        return keccak256(abi.encode(lower, upper));
    }

    function validate(State storage self, ModifyLiquidityParams calldata params, int24 spacing) internal view {
        if (
            spacing < TickMath.MIN_TICK_SPACING || spacing > TickMath.MAX_TICK_SPACING
                || params.tickLower < TickMath.MIN_TICK || params.tickUpper > TickMath.MAX_TICK
                || params.tickLower >= params.tickUpper || params.tickLower % spacing != 0
                || params.tickUpper % spacing != 0
        ) {
            revert InvalidRange();
        }
        if (params.salt != saltFor(params.tickLower, params.tickUpper)) revert WrongSalt();
        (uint256 index, bool found) = _find(self, params.tickLower, params.tickUpper);
        if (!found && params.liquidityDelta <= 0) revert UnknownPosition();
        if (!found && index == 3) revert TooManyPositions();
        // Bound before arithmetic; core also accepts only an int128 liquidity delta.
        if (params.liquidityDelta < type(int128).min || params.liquidityDelta > type(int128).max) {
            revert InvalidLiquidity();
        }
        uint128 current = found ? self.positions[index].range.liquidity : 0;
        int256 next = int256(uint256(current)) + params.liquidityDelta;
        if (next < 0 || uint256(next) > Pool.tickSpacingToMaxLiquidityPerTick(spacing)) revert InvalidLiquidity();
    }

    /// @dev Call from the after-liquidity callback following validate(). Amounts come from core, not calldata.
    function refresh(
        State storage self,
        IPoolManager manager,
        PoolId id,
        address owner,
        ModifyLiquidityParams calldata params
    ) internal {
        (uint256 index, bool found) = _find(self, params.tickLower, params.tickUpper);
        (uint128 liquidity,,) = manager.getPositionInfo(id, owner, params.tickLower, params.tickUpper, params.salt);
        if (liquidity == 0) {
            if (found) delete self.positions[index];
        } else {
            if (index == 3) revert TooManyPositions();
            if (!found) {
                self.positions[index] = Position(
                    params.tickLower,
                    params.tickUpper,
                    DepthMath.Range(
                        TickMath.getSqrtPriceAtTick(params.tickLower),
                        TickMath.getSqrtPriceAtTick(params.tickUpper),
                        liquidity
                    )
                );
            } else {
                self.positions[index].range.liquidity = liquidity;
            }
        }
        emit PositionTracked(params.tickLower, params.tickUpper, params.salt, liquidity);
    }

    function ranges(State storage self) internal view returns (DepthMath.Range[3] memory result) {
        for (uint256 i; i < 3; ++i) {
            result[i] = self.positions[i].range;
        }
    }

    function _find(State storage self, int24 lower, int24 upper) private view returns (uint256 index, bool found) {
        index = 3;
        for (uint256 i; i < 3; ++i) {
            Position storage position = self.positions[i];
            if (position.range.liquidity == 0) {
                if (index == 3) index = i;
            } else if (position.tickLower == lower && position.tickUpper == upper) {
                return (i, true);
            }
        }
    }
}
