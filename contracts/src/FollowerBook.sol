// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {MandateTerms} from "./interfaces/IPillar.sol";
import {CuratorRegistry} from "./CuratorRegistry.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ServiceEscrow} from "./ServiceEscrow.sol";

/// @notice Pro-rata follow shares over one Pillar mandate.
/// One raw payment-token unit buys one share before service begins. Shares carry
/// the entire mandate's yield right until ownership freezes at settlement.
contract FollowerBook is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 private immutable unit;
    IERC20 public immutable token0;
    IERC20 public immutable token1;
    ServiceEscrow public immutable escrow;
    IERC20 public immutable payment;

    uint256 public totalShares;
    mapping(address => uint256) public shareBalance;
    uint256 public idle0;
    uint256 public idle1;
    uint256 public pendingYield;
    bool public yieldPulled;
    uint256 private redeemedAfterSettlement;
    mapping(address => uint256) private redeemedBy;
    mapping(address => bool) public yieldClaimed;
    uint256 private claimedShares;

    error InvalidShares();
    error ServiceAssetsLocked();
    error StillActive();
    error EnrollmentClosed();
    error UnsupportedTransfer();
    error CapacityExceeded(uint256 requested, uint256 allowed);

    event Transfer(address indexed from, address indexed to, uint256 shares);
    event Deposited(address indexed follower, uint256 shares, uint256 amount0, uint256 amount1);
    event Redeemed(address indexed follower, uint256 shares, uint256 amount0, uint256 amount1);
    event YieldPulled(uint256 amount);
    event YieldPaid(address indexed follower, uint256 amount);

    constructor(IERC20 token0_, IERC20 token1_, address escrow_) {
        if (address(token0_) == address(0) || address(token1_) == address(0) || escrow_ == address(0)) {
            revert InvalidShares();
        }
        token0 = token0_;
        token1 = token1_;
        escrow = ServiceEscrow(escrow_);
        MandateTerms memory terms = escrow.getTerms();
        // The book can distribute only the follower split. Other allocations need their own beneficiary.
        if (
            terms.buyer == address(this) || terms.managerRecipient == address(this)
                || terms.platformRecipient == address(this)
        ) {
            revert InvalidShares();
        }
        payment = IERC20(terms.paymentToken);
        if ((payment != token0 && payment != token1) || token0 == token1) revert InvalidShares();
        // Leave room for capacity growth across the registry's uint64 seconds domain.
        uint8 decimals = IERC20Metadata(address(payment)).decimals();
        if (decimals > 56) revert InvalidShares();
        unit = 10 ** uint256(decimals);
    }

    /// @notice Maximum follower assets, growing with the manager's verified qualified seconds.
    function capacity() public view returns (uint256) {
        address registry_ = address(escrow.registry());
        if (registry_ == address(0)) return 10_000 * unit;
        address manager = escrow.getTerms().manager;
        uint256 count = CuratorRegistry(registry_).count(manager);
        if (count == 0) return 10_000 * unit;
        CuratorRegistry.Record memory last = CuratorRegistry(registry_).at(manager, count - 1);
        return (10_000 + uint256(last.qualifiedSeconds) * 10) * unit;
    }

    function deposit(uint256 amount0, uint256 amount1) external nonReentrant returns (uint256 shares) {
        if (
            escrow.state() >= ServiceEscrow.State.Active || escrow.followerRecipient() != address(this)
                || escrow.followerBps() == 0 || block.timestamp > escrow.getTerms().activationDeadline
        ) revert EnrollmentClosed();
        shares = payment == token0 ? amount0 : amount1;
        if (shares == 0 || (payment == token0 ? amount1 : amount0) != 0) revert InvalidShares();
        uint256 allowed = capacity();
        if (shares > allowed - totalShares) revert CapacityExceeded(shares, allowed - totalShares);
        uint256 beforeBook = payment.balanceOf(address(this));
        uint256 beforeSender = payment.balanceOf(msg.sender);
        payment.safeTransferFrom(msg.sender, address(this), shares);
        if (
            payment.balanceOf(address(this)) != beforeBook + shares
                || payment.balanceOf(msg.sender) != beforeSender - shares
        ) revert UnsupportedTransfer();
        if (escrow.state() >= ServiceEscrow.State.Active) revert EnrollmentClosed();
        totalShares += shares;
        shareBalance[msg.sender] += shares;
        idle0 += amount0;
        idle1 += amount1;
        emit Deposited(msg.sender, shares, amount0, amount1);
    }

    function redeem(uint256 shares) external nonReentrant returns (uint256 amount0, uint256 amount1) {
        ServiceEscrow.State state = escrow.state();
        if (state == ServiceEscrow.State.Active) revert ServiceAssetsLocked();
        if (shares == 0 || shares > shareBalance[msg.sender]) revert InvalidShares();
        if (state > ServiceEscrow.State.Active) {
            redeemedAfterSettlement += shares;
            redeemedBy[msg.sender] += shares;
        }
        if (payment == token0) amount0 = shares;
        else amount1 = shares;
        shareBalance[msg.sender] -= shares;
        totalShares -= shares;
        idle0 -= amount0;
        idle1 -= amount1;
        _pay(msg.sender, shares);
        emit Redeemed(msg.sender, shares, amount0, amount1);
    }

    function transferShares(address recipient, uint256 shares) external nonReentrant {
        if (
            escrow.isTerminal() || recipient == address(0) || recipient == address(this)
                || shareBalance[msg.sender] < shares
        ) revert InvalidShares();
        shareBalance[msg.sender] -= shares;
        shareBalance[recipient] += shares;
        emit Transfer(msg.sender, recipient, shares);
    }

    /// @notice Pull the follower share of settled service payment into the book.
    function pullYield() external nonReentrant {
        _pullYield();
    }

    function _pullYield() private {
        if (yieldPulled) return;
        if (!escrow.isTerminal() || escrow.followerRecipient() != address(this)) revert StillActive();
        escrow.claimFor(address(this));
        // The escrow records this even when a third party initiated the payment.
        pendingYield = escrow.finalFollowerPayment();
        yieldPulled = true;
        emit YieldPulled(pendingYield);
    }

    function claimYield() external {
        claimYieldFor(msg.sender);
    }

    function claimYieldFor(address holder) public nonReentrant {
        _pullYield();
        uint256 shares = shareBalance[holder] + redeemedBy[holder];
        if (shares == 0 || yieldClaimed[holder]) revert InvalidShares();
        uint256 amount = Math.mulDiv(shares, escrow.finalFollowerPayment(), totalShares + redeemedAfterSettlement);
        yieldClaimed[holder] = true;
        claimedShares += shares;
        pendingYield -= amount;
        if (amount != 0) _pay(holder, amount);
        emit YieldPaid(holder, amount);
    }

    /// @notice Return the unused split (empty book) or integer rounding dust to the manager.
    function returnRemainder() external nonReentrant {
        _pullYield();
        if (claimedShares != totalShares + redeemedAfterSettlement) revert InvalidShares();
        uint256 amount = pendingYield;
        pendingYield = 0;
        if (amount != 0) _pay(escrow.getTerms().managerRecipient, amount);
    }

    function _pay(address recipient, uint256 amount) private {
        uint256 beforeBook = payment.balanceOf(address(this));
        uint256 beforeRecipient = payment.balanceOf(recipient);
        payment.safeTransfer(recipient, amount);
        if (
            payment.balanceOf(address(this)) != beforeBook - amount
                || payment.balanceOf(recipient) != beforeRecipient + amount
        ) revert UnsupportedTransfer();
    }
}
