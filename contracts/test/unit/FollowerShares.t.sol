// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {MandateTerms} from "../../src/interfaces/IPillar.sol";
import {FollowerBook} from "../../src/FollowerBook.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {CuratorRegistry} from "../../src/CuratorRegistry.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract FollowerSharesTest is VaultFixture {
    address internal constant BOB = address(0xB0B2);
    FollowerBook internal book;

    function setUp() public override {
        super.setUp();
        _openBook();
    }

    function _openBook() private {
        book = new FollowerBook(token0, token1, address(escrow));
        escrow.setFollowerRecipient(address(book), 1000);
        token0.approve(address(book), type(uint256).max);
    }

    function _close() private {
        _activate();
        vm.warp(4600);
        escrow.finalize();
    }

    function test_SingleAssetUnitCapacityAndExitBeforeService() public {
        assertEq(book.capacity(), 10_000e6);
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.deposit(1e6, 1e18);
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.deposit(0, 1e18);
        assertEq(book.deposit(10_000e6, 0), 10_000e6);
        vm.expectRevert(abi.encodeWithSelector(FollowerBook.CapacityExceeded.selector, 1, 0));
        book.deposit(1, 0);
        (uint256 first, uint256 second) = book.redeem(10_000e6);
        assertEq(first, 10_000e6);
        assertEq(second, 0);
        assertEq(book.totalShares(), 0);
    }

    function test_PaymentAssetInSecondSlot() public {
        // A separate fixture binds the same payment asset in the other constructor slot.
        ServiceEscrow other = new ServiceEscrow(escrow.getTerms(), address(hook), address(vault), address(this));
        FollowerBook reversed = new FollowerBook(token1, token0, address(other));
        other.setFollowerRecipient(address(reversed), 1000);
        token0.approve(address(reversed), 12e6);
        assertEq(reversed.deposit(0, 12e6), 12e6);
        assertEq(reversed.idle1(), 12e6);
        (uint256 first, uint256 second) = reversed.redeem(12e6);
        assertEq(first, 0);
        assertEq(second, 12e6);
    }

    function test_EnrollmentRequiresAuthorizedPositiveSplit() public {
        ServiceEscrow other = new ServiceEscrow(escrow.getTerms(), address(hook), address(vault), address(this));
        FollowerBook unbound = new FollowerBook(token0, token1, address(other));
        vm.expectRevert(FollowerBook.EnrollmentClosed.selector);
        unbound.deposit(1, 0);
        vm.prank(BOB);
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        other.setFollowerRecipient(address(unbound), 1000);
        vm.expectRevert(ServiceEscrow.InvalidFollowerSplit.selector);
        other.setFollowerRecipient(address(unbound), 1001);
        other.setFollowerRecipient(address(unbound), 0);
        vm.expectRevert(FollowerBook.EnrollmentClosed.selector);
        unbound.deposit(1, 0);
    }

    function test_RecordedCapacityDoesNotReopenSettledEnrollment() public {
        escrow.setRegistry(address(new CuratorRegistry(address(escrow))));
        _close();
        assertEq(book.capacity(), (10_000 + 3_600 * 10) * 1e6);
        vm.expectRevert(FollowerBook.EnrollmentClosed.selector);
        book.deposit(1, 0);
    }

    function test_FixedSplitAndEligibility() public {
        book.deposit(30e6, 0);
        vm.expectRevert(ServiceEscrow.InvalidFollowerSplit.selector);
        escrow.setFollowerRecipient(BOB, 500);
        _activate();
        vm.expectRevert(FollowerBook.ServiceAssetsLocked.selector);
        book.redeem(1);
        vm.expectRevert(FollowerBook.EnrollmentClosed.selector);
        book.deposit(1, 0);
        book.transferShares(BOB, 10e6);
        vm.warp(4600);
        escrow.finalize();
        vm.expectRevert(FollowerBook.EnrollmentClosed.selector);
        book.deposit(1, 0);
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.transferShares(BOB, 1);
        book.claimYieldFor(BOB);
        assertEq(token0.balanceOf(BOB), escrow.finalFollowerPayment() / 3);
    }

    function testFuzz_TwoFollowersConservePrincipalAndYield(
        uint64 aliceSeed,
        uint64 bobSeed,
        bool bobFirst,
        bool directPayment
    ) public {
        uint256 alice = bound(aliceSeed, 1, 4_000e6);
        uint256 bob = bound(bobSeed, 1, 4_000e6);
        book.deposit(alice, 0);
        token0.mint(BOB, bob);
        vm.startPrank(BOB);
        token0.approve(address(book), bob);
        book.deposit(bob, 0);
        vm.stopPrank();
        _close();
        if (directPayment) escrow.claimFor(address(book));
        else book.pullYield();
        uint256 aliceBefore = token0.balanceOf(address(this));
        // Redeem Alice before claiming. Bob keeps his shares until after claiming.
        book.redeem(alice);
        uint256 pool = escrow.finalFollowerPayment();
        uint256 aliceReward = pool * alice / (alice + bob);
        uint256 bobReward = pool * bob / (alice + bob);
        assertEq(pool, 1_140e6);
        address first = bobFirst ? BOB : address(this);
        book.claimYieldFor(first);
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.claimYieldFor(first);
        vm.expectRevert(FollowerBook.InvalidShares.selector);
        book.returnRemainder();
        book.claimYieldFor(bobFirst ? address(this) : BOB);
        vm.prank(BOB);
        book.redeem(bob);
        assertEq(token0.balanceOf(address(this)) - aliceBefore, alice + aliceReward);
        assertEq(token0.balanceOf(BOB), bob + bobReward);
        assertEq(book.pendingYield(), pool - aliceReward - bobReward);
        book.returnRemainder();
        assertEq(token0.balanceOf(PAYEE), pool - aliceReward - bobReward);
        assertEq(token0.balanceOf(address(book)), 0);
        assertEq(book.pendingYield(), 0);
    }

    function test_FourFollowersShareOneRewardPoolAfterTransfer() public {
        address[4] memory holders = [address(0xA11CE), BOB, address(0xCA401), address(0xDA7E)];
        uint256[4] memory principal = [uint256(5_000e6), 2_000e6, 2_000e6, 1_000e6];
        for (uint256 i; i < holders.length; ++i) {
            token0.mint(holders[i], principal[i]);
            vm.startPrank(holders[i]);
            token0.approve(address(book), principal[i]);
            book.deposit(principal[i], 0);
            vm.stopPrank();
        }
        _activate();
        vm.prank(holders[0]);
        book.transferShares(holders[1], 1_000e6);
        principal[0] -= 1_000e6;
        principal[1] += 1_000e6;
        vm.warp(4600);
        escrow.finalize();
        assertEq(escrow.finalFollowerPayment(), 1_140e6);
        uint256[4] memory rewards = [uint256(456e6), 342e6, 228e6, 114e6];
        // Settle in reverse order, reducing outstanding principal after each claim.
        for (uint256 remaining = holders.length; remaining > 0; --remaining) {
            uint256 i = remaining - 1;
            book.claimYieldFor(holders[i]);
            assertEq(token0.balanceOf(holders[i]), rewards[i]);
            vm.prank(holders[i]);
            book.redeem(principal[i]);
            assertEq(token0.balanceOf(holders[i]), principal[i] + rewards[i]);
        }
        assertEq(book.totalShares(), 0);
        assertEq(book.pendingYield(), 0);
        assertEq(token0.balanceOf(address(book)), 0);
    }

    function test_NoFollowersReturnsUnusedSplitToManager() public {
        _close();
        book.returnRemainder();
        escrow.claimFor(PAYEE);
        assertEq(token0.balanceOf(PAYEE), 11_400e6);
    }

    function test_CancelledMandateReturnsPrincipalAndZeroYield() public {
        book.deposit(20e6, 0);
        vm.prank(BUYER);
        escrow.cancelBeforeActivation();
        book.claimYield();
        (uint256 principal,) = book.redeem(20e6);
        assertEq(principal, 20e6);
        assertEq(book.pendingYield(), 0);
    }

    function _depositFor(address holder, uint256 amount) private {
        token0.mint(holder, amount);
        vm.startPrank(holder);
        token0.approve(address(book), amount);
        book.deposit(amount, 0);
        vm.stopPrank();
    }

    function _assertExpired(bool funded) private {
        _depositFor(BOB, 30e6);
        if (funded) {
            vm.prank(BUYER);
            escrow.fund();
        }
        uint64 deadline = escrow.getTerms().activationDeadline;
        vm.warp(deadline);
        vm.expectRevert(ServiceEscrow.NotYetExpired.selector);
        escrow.expireUnactivated();
        vm.warp(uint256(deadline) + 1);
        vm.prank(BOB);
        escrow.expireUnactivated();
        assertEq(uint8(escrow.state()), uint8(ServiceEscrow.State.Cancelled));
        assertEq(escrow.finalFollowerPayment(), 0);
        assertEq(escrow.claimable(BUYER), funded ? BUDGET : 0);
        escrow.claimFor(BUYER);
        assertEq(token0.balanceOf(BUYER), BUDGET);
        assertEq(escrow.totalClaimed(), funded ? BUDGET : 0);
        book.claimYieldFor(BOB);
        vm.prank(BOB);
        book.redeem(30e6);
        book.returnRemainder();
        assertEq(token0.balanceOf(BOB), 30e6);
        assertEq(token0.balanceOf(address(book)), 0);
        assertEq(token0.balanceOf(address(escrow)), 0);
    }

    function test_FundedExpiryReturnsBuyerBudgetAndFollowerPrincipal() public {
        _assertExpired(true);
    }

    function test_UnfundedExpiryReturnsFollowerPrincipalWithoutBuyerClaim() public {
        _assertExpired(false);
    }

    function test_EarlyTerminationWithTwoHoldersAndPartialRedemptions() public {
        address alice = address(0xA11CE);
        _depositFor(alice, 75e6);
        _depositFor(BOB, 25e6);
        _activate();
        vm.warp(2800);
        escrow.terminateEarly();
        assertEq(uint8(escrow.state()), uint8(ServiceEscrow.State.Terminated));
        assertEq(escrow.claimable(BUYER), 6000e6);
        assertEq(escrow.claimable(PAYEE), 5130e6);
        assertEq(escrow.claimable(PLATFORM), 300e6);
        assertEq(escrow.finalFollowerPayment(), 570e6);
        escrow.claimFor(address(book));
        vm.prank(alice);
        book.redeem(20e6);
        book.claimYieldFor(BOB);
        book.claimYieldFor(alice);
        vm.prank(alice);
        book.redeem(55e6);
        vm.prank(BOB);
        book.redeem(25e6);
        book.returnRemainder();
        assertEq(token0.balanceOf(alice), 75e6 + 427_500_000);
        assertEq(token0.balanceOf(BOB), 25e6 + 142_500_000);
        assertEq(token0.balanceOf(address(book)), 0);
        escrow.claimFor(PAYEE);
        escrow.claimFor(PLATFORM);
        escrow.claimFor(BUYER);
        assertEq(escrow.totalClaimed(), BUDGET);
        assertEq(token0.balanceOf(address(escrow)), 0);
    }

    function test_BuyerAlsoReceivesManagerPlatformAndFollowerPayouts() public {
        _deploy(BUYER, BUYER);
        _openBook();
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        vm.prank(BUYER);
        token0.approve(address(escrow), BUDGET);
        _depositFor(BUYER, 80e6);
        _depositFor(BOB, 20e6);
        _activate();
        vm.warp(2800);
        escrow.terminateEarly();
        assertEq(escrow.claimable(BUYER), BUDGET - 570e6);
        escrow.claimFor(BUYER);
        escrow.claimFor(BUYER);
        book.claimYieldFor(BUYER);
        book.claimYieldFor(BOB);
        vm.prank(BUYER);
        book.redeem(80e6);
        vm.prank(BOB);
        book.redeem(20e6);
        book.returnRemainder();
        assertEq(token0.balanceOf(BUYER), BUDGET - 570e6 + 456e6 + 80e6);
        assertEq(token0.balanceOf(BOB), 114e6 + 20e6);
        assertEq(escrow.totalClaimed(), BUDGET);
        assertEq(token0.balanceOf(address(escrow)), 0);
        assertEq(token0.balanceOf(address(book)), 0);
    }

    function test_BookCannotAlsoBeAnEscrowPayoutBeneficiary() public {
        for (uint256 i; i < 3; ++i) {
            address nextBook = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
            MandateTerms memory terms = escrow.getTerms();
            if (i == 0) terms.buyer = nextBook;
            else if (i == 1) terms.managerRecipient = nextBook;
            else terms.platformRecipient = nextBook;
            ServiceEscrow other = new ServiceEscrow(terms, address(hook), address(vault), address(this));
            vm.expectRevert(FollowerBook.InvalidShares.selector);
            new FollowerBook(token0, token1, address(other));
        }
    }

    function test_TaxedTransfersRollBackWithoutImpairingOtherDeposits() public {
        token0.setTaxed(true);
        vm.expectRevert(FollowerBook.UnsupportedTransfer.selector);
        book.deposit(100e6, 0);
        assertEq(book.totalShares(), 0);
        token0.setTaxed(false);
        book.deposit(100e6, 0);
        token0.setSenderTaxed(true);
        token0.mint(address(book), 10e6);
        vm.expectRevert(FollowerBook.UnsupportedTransfer.selector);
        book.redeem(100e6);
        assertEq(book.idle0(), 100e6);
        assertEq(book.shareBalance(address(this)), 100e6);
    }
}
