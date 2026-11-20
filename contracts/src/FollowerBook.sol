// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {CuratorRegistry} from "./CuratorRegistry.sol";
import {MandateTerms, IPillarHook, IServiceEscrowBinding} from "./interfaces/IPillar.sol";
import {ServiceAccounting} from "./libraries/ServiceAccounting.sol";

/// @notice Pro-rata follow shares over one Pillar mandate.
/// Shares carry a virtual offset against first-depositor inflation. The book
/// holds its own assets, so manager capital in the vault cannot impair claims.
/// Yield is the follower share of measured service payment from the escrow.
contract FollowerBook {
    using SafeERC20 for IERC20;

    uint256 private constant SHARE_OFFSET = 1_000_000;
    uint256 private constant BASE_CAPACITY = 10_000e18;
    uint256 private constant CAPACITY_PER_QUALIFIED_SECOND = 10e18;
    IERC20 public immutable token0;
    IERC20 public immutable token1;
    IServiceEscrowBinding public immutable escrow;

    uint256 public totalShares;
    mapping(address => uint256) public shareBalance;
    uint256 public idle0;
    uint256 public idle1;
    uint256 public pendingYield;

    error InvalidShares();
    error ServiceAssetsLocked();
    error StillActive();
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
        escrow = IServiceEscrowBinding(escrow_);
    }

    /// @notice Maximum follower assets, growing with the manager's verified qualified seconds.
    function capacity() public view returns (uint256) {
        address registry_ = escrow.registry();
        if (registry_ == address(0)) return BASE_CAPACITY;
        address manager = escrow.getTerms().manager;
        uint256 count = CuratorRegistry(registry_).count(manager);
        if (count == 0) return BASE_CAPACITY;
        CuratorRegistry.Record memory last = CuratorRegistry(registry_).at(manager, count - 1);
        return BASE_CAPACITY + uint256(last.qualifiedSeconds) * CAPACITY_PER_QUALIFIED_SECOND;
    }

    function deposit(uint256 amount0, uint256 amount1) external returns (uint256 shares) {
        uint256 assets = amount0 + amount1;
        if (assets == 0) revert InvalidShares();
        uint256 allowed = capacity();
        if (idle0 + idle1 + assets > allowed) revert CapacityExceeded(idle0 + idle1 + assets, allowed);
        uint256 supply = totalShares;
        shares = supply == 0 ? assets : Math.mulDiv(assets, supply + SHARE_OFFSET, idle0 + idle1 + 1);
        totalShares += shares;
        shareBalance[msg.sender] += shares;
        if (amount0 != 0) token0.safeTransferFrom(msg.sender, address(this), amount0);
        if (amount1 != 0) token1.safeTransferFrom(msg.sender, address(this), amount1);
        idle0 += amount0;
        idle1 += amount1;
        emit Deposited(msg.sender, shares, amount0, amount1);
    }

    function redeem(uint256 shares) external returns (uint256 amount0, uint256 amount1) {
        (ServiceAccounting.Clock memory clock,) = IPillarHook(escrow.hook()).getClock();
        if (clock.started && !clock.isSealed) revert ServiceAssetsLocked();
        uint256 supply = totalShares;
        if (shares == 0 || shares > shareBalance[msg.sender]) revert InvalidShares();
        amount0 = Math.mulDiv(shares, idle0, supply + SHARE_OFFSET);
        amount1 = Math.mulDiv(shares, idle1, supply + SHARE_OFFSET);
        if (shares == supply) {
            amount0 = idle0;
            amount1 = idle1;
        }
        shareBalance[msg.sender] -= shares;
        totalShares -= shares;
        idle0 -= amount0;
        idle1 -= amount1;
        if (amount0 != 0) token0.safeTransfer(msg.sender, amount0);
        if (amount1 != 0) token1.safeTransfer(msg.sender, amount1);
        emit Redeemed(msg.sender, shares, amount0, amount1);
    }

    function transferShares(address recipient, uint256 shares) external {
        if (recipient == address(0) || shareBalance[msg.sender] < shares) revert InvalidShares();
        shareBalance[msg.sender] -= shares;
        shareBalance[recipient] += shares;
        emit Transfer(msg.sender, recipient, shares);
    }

    /// @notice Pull the follower share of settled service payment into the book.
    function pullYield() external {
        MandateTerms memory terms = escrow.getTerms();
        IERC20 payment = IERC20(terms.paymentToken);
        uint256 beforeBalance = payment.balanceOf(address(this));
        escrow.claimFor(address(this));
        uint256 received = payment.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert StillActive();
        pendingYield += received;
        emit YieldPulled(received);
    }

    function claimYield() external {
        uint256 supply = totalShares;
        uint256 shares = shareBalance[msg.sender];
        if (supply == 0 || shares == 0 || pendingYield == 0) revert InvalidShares();
        uint256 amount = Math.mulDiv(shares, pendingYield, supply);
        pendingYield -= amount;
        MandateTerms memory terms = escrow.getTerms();
        IERC20(terms.paymentToken).safeTransfer(msg.sender, amount);
        emit YieldPaid(msg.sender, amount);
    }
}
