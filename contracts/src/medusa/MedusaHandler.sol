// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {MedusaFixture} from "./MedusaFixture.sol";
import {FollowerBook} from "../FollowerBook.sol";
import {PillarVault} from "../PillarVault.sol";
import {ServiceAccounting} from "../libraries/ServiceAccounting.sol";
import {PositionRegistry} from "../libraries/PositionRegistry.sol";

/// @notice Medusa target with real-core stateful actions and bool-returning properties.
contract MedusaHandler is MedusaFixture {
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;

    FollowerBook internal book;
    uint64 internal previousSeconds;
    uint64 internal previousCheckpoint;
    bytes32 internal sealedData;
    uint256 internal total0;
    uint256 internal total1;
    uint256 internal bookDeposited0;
    uint256 internal bookDeposited1;

    constructor() {
        setUp();
        book = new FollowerBook(token0, token1, address(escrow));
        escrow.setFollowerRecipient(address(book), 1000);
        token0.approve(address(book), type(uint256).max);
        bookDeposited0 = 1_000e6;
        book.deposit(bookDeposited0, 0);
        _activate();
        total0 = token0.totalSupply();
        total1 = token1.totalSupply();
    }

    function fuzzSwap(uint256 seed) external {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (clock.isSealed) return;
        int24 target = int24(int256(seed % 601) - 300);
        (uint160 price,,,) = core.getSlot0(key.toId());
        uint160 targetPrice = TickMath.getSqrtPriceAtTick(target);
        // Slot0.tick can be one below the exact boundary reached on a downward swap.
        if (targetPrice == price) return;
        _swap(targetPrice < price, target);
    }

    function fuzzRepair() external {
        (PillarVault.RebalanceStatus status, uint256 nonce,) = vault.canRebalance();
        if (status != PillarVault.RebalanceStatus.Ready) return;
        (, int24 tick,,) = core.getSlot0(key.toId());
        int24 center = tick / 60 * 60;
        if (tick < 0 && tick % 60 != 0) center -= 60;
        PillarVault.Target[] memory targets = new PillarVault.Target[](1);
        targets[0] = PillarVault.Target(center - 120, center + 120, 1e18);
        vault.rebalance(
            PillarVault.RebalancePlan(nonce, uint64(block.timestamp + 60), tick, 0, targets, 1e20, 1e20, 0, 0)
        );
    }

    function fuzzDeposit(uint256 seed) external {
        vault.deposit(seed % 1e16, seed % 1e16);
    }

    function fuzzCheckpoint() external {
        hook.checkpoint();
    }

    function fuzzAdvance(uint256 seed) external {
        vm.warp(block.timestamp + seed % 901);
    }

    function fuzzFinalize() external {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (block.timestamp < clock.endTime) return;
        escrow.finalize();
    }

    function fuzzClaim(uint256 seed) external {
        if (!escrow.isTerminal()) return;
        address beneficiary = seed % 3 == 0 ? BUYER : seed % 3 == 1 ? PAYEE : PLATFORM;
        escrow.claimFor(beneficiary);
    }

    function fuzzCollect() external {
        vault.collectFees();
    }

    function fuzzFollowerRedeem(uint256 seed) external {
        if (!escrow.isTerminal()) return;
        uint256 shares = book.shareBalance(address(this));
        if (shares != 0) book.redeem(seed % shares + 1);
    }

    function fuzzFollowerTransfer(uint256 seed) external {
        if (escrow.isTerminal()) return;
        uint256 shares = book.shareBalance(address(this));
        if (shares == 0) return;
        uint256 amount = shares / 2 + 1;
        if (amount > shares) amount = shares;
        book.transferShares(address(uint160(0x9000 + seed % 100)), amount);
    }

    /// @notice Medusa treats false as a failed property.
    function property_invariants() external returns (bool) {
        (ServiceAccounting.Clock memory clock, uint64 seconds_) = hook.getClock();
        if (seconds_ > 3600 || seconds_ < previousSeconds) return false;
        if (clock.lastCheckpoint < previousCheckpoint || clock.lastCheckpoint > clock.endTime) return false;
        if (clock.startTime > clock.endTime || clock.qualifiedSeconds > clock.endTime - clock.startTime) return false;
        previousSeconds = seconds_;
        previousCheckpoint = clock.lastCheckpoint;

        (ServiceAccounting.Settlement memory result,) = escrow.previewSettlement();
        if (clock.isSealed) {
            bytes32 data = keccak256(abi.encode(clock, result, escrow.totalFinalized()));
            if (sealedData == bytes32(0)) sealedData = data;
            else if (data != sealedData) return false;
        }
        uint256 outstanding = escrow.claimable(BUYER) + escrow.claimable(PAYEE) + escrow.claimable(PLATFORM)
            + escrow.claimable(address(book));
        if (escrow.totalClaimed() + outstanding > BUDGET) return false;
        if (escrow.isTerminal() && escrow.totalClaimed() + outstanding != BUDGET) return false;
        if (token0.balanceOf(address(escrow)) + escrow.totalClaimed() != BUDGET) return false;
        if (core.isUnlocked() || vault.operationInProgress()) return false;

        PositionRegistry.Position[3] memory positions = hook.getPositions();
        for (uint256 i; i < 3; ++i) {
            if (positions[i].range.liquidity == 0) continue;
            if (
                _liquidity(address(vault), positions[i].tickLower, positions[i].tickUpper)
                    != positions[i].range.liquidity
            ) {
                return false;
            }
            if (_liquidity(address(this), positions[i].tickLower, positions[i].tickUpper) != 0) return false;
            if (_liquidity(address(hook), positions[i].tickLower, positions[i].tickUpper) != 0) return false;
        }

        if (
            token0.balanceOf(address(this)) + token0.balanceOf(address(core)) + token0.balanceOf(address(vault))
                    + token0.balanceOf(address(escrow)) + token0.balanceOf(address(book)) + token0.balanceOf(BUYER)
                    + token0.balanceOf(PAYEE) + token0.balanceOf(PLATFORM) != total0
        ) return false;
        if (
            token1.balanceOf(address(this)) + token1.balanceOf(address(core)) + token1.balanceOf(address(vault))
                    + token1.balanceOf(address(escrow)) + token1.balanceOf(address(book)) != total1
        ) return false;

        if (book.totalShares() == 0 && (book.idle0() != 0 || book.idle1() != 0)) return false;
        if (book.idle0() > bookDeposited0 || book.idle1() > bookDeposited1) return false;
        if (book.shareBalance(address(this)) > book.totalShares()) return false;
        return true;
    }
}
