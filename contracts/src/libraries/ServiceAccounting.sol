// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";

library ServiceAccounting {
    struct Clock {
        bool started;
        bool isSealed;
        bool currentlyQualified;
        uint64 startTime;
        uint64 endTime;
        uint64 lastCheckpoint;
        uint64 qualifiedSeconds;
    }

    struct Settlement {
        uint64 qualifiedSeconds;
        uint256 grossEarned;
        uint256 platformFee;
        uint256 managerPayment;
        uint256 buyerRefund;
    }

    error InvalidClockState();
    error InvalidAccountingInput();

    function start(Clock storage self, uint64 duration) internal {
        if (self.started || self.isSealed || duration == 0 || block.timestamp > type(uint64).max - duration) {
            revert InvalidClockState();
        }
        self.started = true;
        self.startTime = uint64(block.timestamp);
        self.endTime = uint64(block.timestamp + duration);
        self.lastCheckpoint = self.startTime;
    }

    function checkpoint(Clock storage self) internal {
        if (!self.started || self.isSealed) return;
        uint64 time = block.timestamp < self.endTime ? uint64(block.timestamp) : self.endTime;
        if (time <= self.lastCheckpoint) return;
        if (self.currentlyQualified) self.qualifiedSeconds += time - self.lastCheckpoint;
        self.lastCheckpoint = time;
    }

    function preview(Clock storage self) internal view returns (uint64 seconds_) {
        seconds_ = self.qualifiedSeconds;
        if (!self.started || self.isSealed || !self.currentlyQualified) return seconds_;
        uint64 time = block.timestamp < self.endTime ? uint64(block.timestamp) : self.endTime;
        if (time > self.lastCheckpoint) seconds_ += time - self.lastCheckpoint;
    }

    function seal(Clock storage self) internal returns (uint64) {
        checkpoint(self);
        self.isSealed = true;
        return self.qualifiedSeconds;
    }

    function settle(uint128 budget, uint64 qualified, uint64 duration, uint16 feeBps)
        internal
        pure
        returns (Settlement memory result)
    {
        if (duration == 0 || qualified > duration || feeBps > 1000) revert InvalidAccountingInput();
        result.qualifiedSeconds = qualified;
        result.grossEarned = FullMath.mulDiv(budget, qualified, duration);
        result.platformFee = FullMath.mulDiv(result.grossEarned, feeBps, 10000);
        result.managerPayment = result.grossEarned - result.platformFee;
        result.buyerRefund = budget - result.grossEarned;
    }
}
