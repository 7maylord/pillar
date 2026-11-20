// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CuratorRegistry} from "../../src/CuratorRegistry.sol";
import {FollowerBook} from "../../src/FollowerBook.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract FollowerSharesTest is VaultFixture {
    address constant FOLLOWER_B = address(0xB0B);

    function _book() internal returns (FollowerBook book) {
        book = new FollowerBook(token0, token1, address(escrow));
        token0.approve(address(book), type(uint256).max);
        token1.approve(address(book), type(uint256).max);
    }

    function test_FollowerDepositMintsSharesAndTracksIdle() public {
        FollowerBook book = _book();
        uint256 shares = book.deposit(1e18, 2e18);
        assertEq(shares, 3e18);
        assertEq(book.shareBalance(address(this)), shares);
        (uint256 idle0, uint256 idle1) = (book.idle0(), book.idle1());
        assertEq(idle0, 1e18);
        assertEq(idle1, 2e18);
    }

    function test_SecondFollowerGetsProRataShares() public {
        FollowerBook book = _book();
        book.deposit(1e18, 1e18);
        token0.mint(FOLLOWER_B, 1e18);
        token1.mint(FOLLOWER_B, 3e18);
        vm.prank(FOLLOWER_B);
        token0.approve(address(book), type(uint256).max);
        vm.prank(FOLLOWER_B);
        token1.approve(address(book), type(uint256).max);
        vm.prank(FOLLOWER_B);
        uint256 shares = book.deposit(1e18, 3e18);
        assertApproxEqAbs(shares, 4e18, 1e12);
        assertEq(book.shareBalance(FOLLOWER_B), shares);
    }

    function test_RedeemIsLockedDuringActiveService() public {
        FollowerBook book = _book();
        uint256 shares = book.deposit(1e18, 1e18);
        _activate();
        vm.expectRevert(FollowerBook.ServiceAssetsLocked.selector);
        book.redeem(shares);
    }

    function test_SharesAreTransferableDuringService() public {
        FollowerBook book = _book();
        uint256 shares = book.deposit(1e18, 1e18);
        _activate();
        book.transferShares(FOLLOWER_B, shares / 2);
        assertEq(book.shareBalance(FOLLOWER_B), shares / 2);
    }

    function test_RedeemAfterSettlementReturnsProRataAssets() public {
        FollowerBook book = _book();
        uint256 shares = book.deposit(1e18, 2e18);
        _activate();
        vm.warp(1000 + 3600);
        escrow.finalize();
        uint256 before0 = token0.balanceOf(address(this));
        uint256 before1 = token1.balanceOf(address(this));
        book.redeem(shares);
        assertApproxEqAbs(token0.balanceOf(address(this)) - before0, 1e18, 1e12);
        assertApproxEqAbs(token1.balanceOf(address(this)) - before1, 2e18, 1e12);
        assertEq(book.idle0(), 0);
        assertEq(book.idle1(), 0);
        assertEq(book.totalShares(), 0);
    }

    function test_ZeroDepositIsRejected() public {
        FollowerBook book = _book();
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.deposit(0, 0);
    }

    function test_FollowerSplitIsManagerOnlyAndBounded() public {
        vm.prank(FOLLOWER_B);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.setFollowerRecipient(address(this), 1000);
        vm.expectRevert(ServiceEscrow.InvalidFollowerSplit.selector);
        escrow.setFollowerRecipient(address(this), 1001);
    }

    function test_CapacityGrowsWithVerifiedCuratorRecord() public {
        FollowerBook book = _book();
        assertEq(book.capacity(), 10_000e18);
        CuratorRegistry registry = new CuratorRegistry(address(escrow));
        escrow.setRegistry(address(registry));
        assertEq(book.capacity(), 10_000e18);
        _activate();
        vm.warp(1000 + 3600);
        escrow.finalize();
        assertTrue(book.capacity() > 10_000e18);
        uint256 allowed = book.capacity();
        vm.expectRevert(abi.encodeWithSelector(FollowerBook.CapacityExceeded.selector, 100_000e18, allowed));
        book.deposit(100_000e18, 0);
    }

    function test_ServiceYieldIsSplitAndClaimableProRata() public {
        FollowerBook book = _book();
        book.deposit(1e18, 1e18);
        escrow.setFollowerRecipient(address(book), 1000);
        _activate();
        vm.warp(1000 + 3600);
        escrow.finalize();
        book.pullYield();
        assertTrue(book.pendingYield() > 0);
        uint256 before = token0.balanceOf(address(this));
        book.claimYield();
        assertTrue(token0.balanceOf(address(this)) > before);
        assertEq(book.pendingYield(), 0);
    }
}
