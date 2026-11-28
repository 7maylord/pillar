// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {StdInvariant} from "forge-std/StdInvariant.sol";
import {Test} from "forge-std/Test.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

contract StackHandler is VaultFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    uint256[8] public successes;
    uint64 internal previousSeconds;
    uint64 internal previousCheckpoint;
    bytes32 internal sealedData;
    uint256 internal total0;
    uint256 internal total1;

    function start() public {
        setUp();
        _activate();
        total0 = token0.totalSupply();
        total1 = token1.totalSupply();
        check();
    }

    function swap(uint256 seed) external {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (clock.isSealed) return;
        int24 target = int24(int256(seed % 601) - 300);
        (uint160 price,,,) = core.getSlot0(key.toId());
        uint160 targetPrice = TickMath.getSqrtPriceAtTick(target);
        // Slot0.tick can be one below the exact boundary reached on a downward swap.
        if (targetPrice == price) return;
        _swap(targetPrice < price, target);
        ++successes[0];
        check();
    }

    function repair() external {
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
        ++successes[1];
        check();
    }

    function deposit(uint256 seed) external {
        uint256 amount = seed % 1e16;
        vault.deposit(amount, amount);
        ++successes[2];
        check();
    }

    function checkpoint() external {
        hook.checkpoint();
        ++successes[3];
        check();
    }

    function advance(uint256 seed) external {
        vm.warp(block.timestamp + seed % 901);
        ++successes[4];
        check();
    }

    function finalize() public {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (block.timestamp < clock.endTime) return;
        escrow.finalize();
        ++successes[5];
        check();
    }

    function claim(uint256 seed) public {
        if (!escrow.isTerminal()) return;
        address beneficiary = seed % 3 == 0 ? BUYER : seed % 3 == 1 ? PAYEE : PLATFORM;
        escrow.claimFor(beneficiary);
        ++successes[6];
        check();
    }

    function collect() external {
        vault.collectFees();
        ++successes[7];
        check();
    }

    function finish() external {
        (ServiceAccounting.Clock memory clock,) = hook.getClock();
        if (block.timestamp < clock.endTime) vm.warp(clock.endTime);
        finalize();
        claim(0);
        claim(1);
        claim(2);
        vault.unwind();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        check();
        assertEq(escrow.totalClaimed(), BUDGET);
    }

    function check() public {
        (ServiceAccounting.Clock memory clock, uint64 seconds_) = hook.getClock();
        assertGe(seconds_, previousSeconds);
        assertLe(seconds_, 3600);
        assertGe(clock.lastCheckpoint, previousCheckpoint);
        assertLe(clock.lastCheckpoint, clock.endTime);
        previousSeconds = seconds_;
        previousCheckpoint = clock.lastCheckpoint;
        (ServiceAccounting.Settlement memory result,) = escrow.previewSettlement();
        if (clock.isSealed) {
            bytes32 data = keccak256(abi.encode(clock, result, escrow.totalFinalized()));
            if (sealedData == bytes32(0)) sealedData = data;
            assertEq(data, sealedData);
        }
        uint256 outstanding = escrow.claimable(BUYER) + escrow.claimable(PAYEE) + escrow.claimable(PLATFORM);
        assertLe(escrow.totalClaimed() + outstanding, BUDGET);
        if (escrow.isTerminal()) assertEq(escrow.totalClaimed() + outstanding, BUDGET);
        assertEq(token0.balanceOf(address(escrow)) + escrow.totalClaimed(), BUDGET);
        PositionRegistry.Position[3] memory positions = hook.getPositions();
        for (uint256 i; i < 3; ++i) {
            if (positions[i].range.liquidity == 0) continue;
            assertEq(
                _liquidity(address(vault), positions[i].tickLower, positions[i].tickUpper), positions[i].range.liquidity
            );
            assertEq(_liquidity(address(this), positions[i].tickLower, positions[i].tickUpper), 0);
            assertEq(_liquidity(address(hook), positions[i].tickLower, positions[i].tickUpper), 0);
            for (uint256 j; j < i; ++j) {
                assertTrue(
                    positions[i].tickLower != positions[j].tickLower || positions[i].tickUpper != positions[j].tickUpper
                );
            }
        }
        assertEq(
            token0.balanceOf(address(this)) + token0.balanceOf(address(core)) + token0.balanceOf(address(vault))
                + token0.balanceOf(address(escrow)) + token0.balanceOf(BUYER) + token0.balanceOf(PAYEE)
                + token0.balanceOf(PLATFORM),
            total0
        );
        assertEq(
            token1.balanceOf(address(this)) + token1.balanceOf(address(core)) + token1.balanceOf(address(vault)), total1
        );
        _assertSettled();
    }
}

contract StackInvariantTest is StdInvariant, Test {
    StackHandler handler;

    function setUp() public {
        handler = new StackHandler();
        handler.start();
        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = handler.swap.selector;
        selectors[1] = handler.repair.selector;
        selectors[2] = handler.deposit.selector;
        selectors[3] = handler.checkpoint.selector;
        selectors[4] = handler.advance.selector;
        selectors[5] = handler.finalize.selector;
        selectors[6] = handler.claim.selector;
        selectors[7] = handler.collect.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
        targetContract(address(handler));
    }

    function invariant_ClockCustodyRegistryAndSettlement() public {
        handler.check();
    }

    function afterInvariant() public {
        handler.finish();
    }

    function test_RepeatedTargetAtDownwardTickBoundarySkipsOnlyTheEqualPrice() public {
        handler.swap(516); // tick +216
        handler.swap(300); // down to the price at tick zero
        handler.swap(300);
        assertEq(handler.successes(0), 2);
        handler.swap(301);
        assertEq(handler.successes(0), 3);
    }

    function test_HandlerActionsAreReachable() public {
        handler.swap(120);
        handler.advance(600);
        handler.repair();
        handler.deposit(1000);
        handler.checkpoint();
        handler.collect();
        handler.finish();
        for (uint256 i; i < 8; ++i) {
            assertGt(handler.successes(i), 0);
        }
    }
}
