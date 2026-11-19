// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

/// @notice Conservative, contiguous, fee-exclusive curve-input capacity in raw token units.
library DepthMath {
    using SafeCast for uint256;

    uint256 internal constant Q96 = 1 << 96;
    bytes32 internal constant METRIC_VERSION = keccak256("POOL_RELATIVE_NET_INPUT_V1");

    struct Range {
        uint160 lower;
        uint160 upper;
        uint128 liquidity;
    }

    struct Multipliers {
        uint160 lower;
        uint160 upper;
    }

    struct Depth {
        uint256 capacity0;
        uint256 capacity1;
        uint160 stop0;
        uint160 stop1;
    }

    error InvalidPriceMove();
    error InvalidPrice();
    error InvalidRange();

    /// @dev Compute once at deployment. Rounding tightens the price band in both directions.
    function multipliers(uint16 bps) internal pure returns (Multipliers memory result) {
        if (bps == 0 || bps > 1000) revert InvalidPriceMove();
        uint256 lowerSquared = Math.ceilDiv((1 << 192) * (10000 - uint256(bps)), 10000);
        uint256 upperSquared = (1 << 192) * (10000 + uint256(bps)) / 10000;
        result.lower = Math.sqrt(lowerSquared, Math.Rounding.Ceil).toUint160();
        result.upper = Math.sqrt(upperSquared).toUint160();
    }

    /// @dev `ratio` must come from multipliers(), fixed by the caller's immutable configuration.
    function priceBounds(uint160 price, Multipliers memory ratio) internal pure returns (uint160 lower, uint160 upper) {
        if (price < TickMath.MIN_SQRT_PRICE || price >= TickMath.MAX_SQRT_PRICE) revert InvalidPrice();
        uint256 down = FullMath.mulDivRoundingUp(price, ratio.lower, Q96);
        uint256 up = FullMath.mulDiv(price, ratio.upper, Q96);
        // Core swap limits are strictly inside the global boundaries. Clamp before narrowing the upper value.
        down = Math.max(down, TickMath.MIN_SQRT_PRICE + 1);
        up = Math.min(up, TickMath.MAX_SQRT_PRICE - 1);
        lower = Math.min(down, price).toUint160();
        upper = Math.max(up, price).toUint160();
    }

    function measure(uint160 price, Multipliers memory ratio, Range[3] memory ranges)
        internal
        pure
        returns (Depth memory depth)
    {
        for (uint256 i; i < 3; ++i) {
            Range memory r = ranges[i];
            if (
                r.liquidity != 0
                    && (r.lower < TickMath.MIN_SQRT_PRICE || r.upper > TickMath.MAX_SQRT_PRICE || r.lower >= r.upper)
            ) {
                revert InvalidRange();
            }
        }
        (uint160 lower, uint160 upper) = priceBounds(price, ratio);
        (depth.capacity0, depth.stop0) = _walk(price, lower, ranges, true);
        (depth.capacity1, depth.stop1) = _walk(price, upper, ranges, false);
    }

    function _walk(uint160 price, uint160 limit, Range[3] memory ranges, bool decreasing)
        private
        pure
        returns (uint256 capacity, uint160 stop)
    {
        stop = price;
        if (limit == price) return (0, stop);
        uint160[8] memory boundaries;
        boundaries[0] = decreasing ? limit : price;
        boundaries[1] = decreasing ? price : limit;
        uint160 low = boundaries[0];
        uint160 high = boundaries[1];
        uint256 count = 2;
        for (uint256 i; i < 3; ++i) {
            if (ranges[i].liquidity == 0) continue;
            uint160 a = ranges[i].lower;
            uint160 b = ranges[i].upper;
            if (a > low && a < high) count = _insert(boundaries, count, a);
            if (b > low && b < high) count = _insert(boundaries, count, b);
        }
        // At most six position boundaries plus the current price and directional limit: seven segments.
        for (uint256 step = 1; step < count; ++step) {
            uint256 index = decreasing ? count - step - 1 : step - 1;
            uint160 a = boundaries[index];
            uint160 b = boundaries[index + 1];
            uint256 liquidity;
            for (uint256 i; i < 3; ++i) {
                if (ranges[i].lower <= a && ranges[i].upper >= b) liquidity += ranges[i].liquidity;
            }
            if (liquidity == 0) break;
            // Registry validation bounds each position by core's max-liquidity-per-tick limit.
            uint128 active = liquidity.toUint128();
            capacity += decreasing
                ? SqrtPriceMath.getAmount0Delta(a, b, active, false)
                : SqrtPriceMath.getAmount1Delta(a, b, active, false);
            stop = decreasing ? a : b;
        }
    }

    function _insert(uint160[8] memory boundaries, uint256 count, uint160 value) private pure returns (uint256) {
        uint256 i;
        while (i < count && boundaries[i] < value) ++i;
        if (i < count && boundaries[i] == value) return count;
        for (uint256 j = count; j > i; --j) {
            boundaries[j] = boundaries[j - 1];
        }
        boundaries[i] = value;
        return count + 1;
    }
}
