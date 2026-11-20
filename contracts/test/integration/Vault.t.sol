// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {FullMath} from "@uniswap/v4-core/src/libraries/FullMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {AccountingToken} from "../fixtures/AccountingToken.sol";
import {SelfCallingHook} from "../fixtures/SelfCallingHook.sol";

import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract VaultTest is VaultFixture {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;

    function test_T05_OnlyVaultOwnsPositionsAndSpoofedHookDataFails() public {
        _seed();
        assertEq(_liquidity(address(vault), -120, 120), 1e18);
        assertEq(_liquidity(address(this), -120, 120), 0);
        assertEq(_liquidity(address(hook), -120, 120), 0);
        PoolModifyLiquidityTest outsider = new PoolModifyLiquidityTest(core);
        bytes memory reason = abi.encodeWithSelector(PillarHook.Unauthorized.selector);
        vm.expectRevert(
            abi.encodeWithSelector(
                bytes4(keccak256("WrappedError(address,bytes4,bytes,bytes)")),
                address(hook),
                IHooks.beforeAddLiquidity.selector,
                reason,
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        outsider.modifyLiquidity(
            key, ModifyLiquidityParams(-120, 120, 1, PositionRegistry.saltFor(-120, 120)), abi.encode(address(vault))
        );
        vm.expectRevert(
            abi.encodeWithSelector(
                bytes4(keccak256("WrappedError(address,bytes4,bytes,bytes)")),
                address(hook),
                IHooks.beforeRemoveLiquidity.selector,
                reason,
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        outsider.modifyLiquidity(
            key, ModifyLiquidityParams(-120, 120, -1, PositionRegistry.saltFor(-120, 120)), abi.encode(address(vault))
        );
        _assertSettled();
    }

    function test_T21_FeesGoToVaultExactlyOnceWithoutChangingLiquidity() public {
        _activate();
        _swap(true, -30);
        _swap(false, 30);
        (uint256 growth0, uint256 growth1) = core.getFeeGrowthInside(key.toId(), -120, 120);
        (, uint256 last0, uint256 last1) =
            core.getPositionInfo(key.toId(), address(vault), -120, 120, PositionRegistry.saltFor(-120, 120));
        uint256 expected0 = FullMath.mulDiv(growth0 - last0, 1e18, 1 << 128);
        uint256 expected1 = FullMath.mulDiv(growth1 - last1, 1e18, 1 << 128);
        assertGt(expected0, 0);
        assertGt(expected1, 0);
        uint256 balance0 = token0.balanceOf(address(vault));
        uint256 balance1 = token1.balanceOf(address(vault));
        uint256 owner0 = token0.balanceOf(address(this));
        uint256 owner1 = token1.balanceOf(address(this));
        vault.collectFees();
        assertEq(token0.balanceOf(address(vault)), balance0 + expected0);
        assertEq(token1.balanceOf(address(vault)), balance1 + expected1);
        vault.collectFees();
        assertEq(token0.balanceOf(address(vault)), balance0 + expected0);
        assertEq(token1.balanceOf(address(vault)), balance1 + expected1);
        assertEq(token0.balanceOf(address(this)), owner0);
        assertEq(token1.balanceOf(address(this)), owner1);
        assertEq(_liquidity(address(vault), -120, 120), 1e18);
        assertEq(hook.getPositions()[0].range.liquidity, 1e18);
        assertEq(token0.balanceOf(address(escrow)), BUDGET);
        _assertSettled();
    }

    function test_T21_ThreePositionsUnwindAndFeePokesPreserveRegistry() public {
        _seed();
        vault.addLiquidity(-240, 240, 2e18);
        vault.addLiquidity(240, 480, 3e18);
        _swap(true, -30);
        vault.collectFees();
        assertEq(hook.getPositions()[2].range.liquidity, 3e18);
        vault.unwind();
        for (uint256 i; i < 3; ++i) {
            assertEq(hook.getPositions()[i].range.liquidity, 0);
        }
        assertEq(_liquidity(address(vault), -120, 120), 0);
        assertEq(_liquidity(address(vault), -240, 240), 0);
        assertEq(_liquidity(address(vault), 240, 480), 0);
        vault.unwind();
        vault.collectFees();
        vault.addLiquidity(-360, 360, 1e18);
        _assertSettled();
    }

    function test_T25_ActivePrincipalAndFeesLockedUntilFinalized() public {
        _activate();
        _swap(true, -30);
        vault.collectFees();
        vault.deposit(1000, 1000);
        vm.expectRevert(PillarVault.CapitalLocked.selector);
        vault.withdraw(1, 0);
        vm.expectRevert(PillarVault.CapitalLocked.selector);
        vault.unwind();
        vm.expectRevert(PillarVault.SetupClosed.selector);
        vault.addLiquidity(-240, 240, 1e18);
        vm.warp(4600);
        vm.expectRevert(PillarVault.CapitalLocked.selector);
        vault.withdraw(1, 0);
        vm.prank(address(0x123));
        escrow.finalize();
        vault.unwind();
        uint256 balance0 = token0.balanceOf(address(this));
        uint256 balance1 = token1.balanceOf(address(this));
        uint256 idle0 = token0.balanceOf(address(vault));
        uint256 idle1 = token1.balanceOf(address(vault));
        vault.withdraw(idle0, idle1);
        assertEq(token0.balanceOf(address(this)), balance0 + idle0);
        assertEq(token1.balanceOf(address(this)), balance1 + idle1);
        assertEq(token0.balanceOf(address(vault)), 0);
        assertEq(token1.balanceOf(address(vault)), 0);
        assertEq(escrow.totalClaimed(), 0);
        assertEq(token0.balanceOf(address(escrow)), BUDGET);
        _assertSettled();
    }

    function test_T25_T31_EarlyExitUnwindsWithBlockedServiceRecipient() public {
        _activate();
        vm.warp(1600);
        _swap(true, -180);
        vm.warp(2200);
        _swap(false, 0);
        vm.warp(2800);
        escrow.terminateEarly();
        (ServiceAccounting.Settlement memory result,) = escrow.previewSettlement();
        assertEq(result.qualifiedSeconds, 1200);
        assertEq(result.managerPayment, 3800e6);
        assertEq(result.platformFee, 200e6);
        assertEq(result.buyerRefund, 8000e6);
        token0.setBlocked(PAYEE);
        vm.expectRevert(AccountingToken.TransferBlocked.selector);
        escrow.claimFor(PAYEE);
        (uint256 depth0, uint256 depth1,,) = hook.getDepth();
        vault.unwind();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        vm.warp(10000);
        hook.checkpoint();
        escrow.finalize();
        (uint256 final0, uint256 final1,, bool active) = hook.getDepth();
        assertFalse(active);
        assertEq(final0, depth0);
        assertEq(final1, depth1);
        assertEq(hook.previewCurrentDepth().capacity0, 0);
        (, uint64 seconds_) = hook.getClock();
        assertEq(seconds_, 1200);
        assertEq(escrow.claimable(PAYEE), 3800e6);
        assertEq(escrow.totalClaimed(), 0);
        _assertSettled();
    }

    function test_T11_ProductionStackExactNormalSettlement() public {
        _activate();
        vm.warp(1600);
        _swap(true, -180);
        vm.warp(2200);
        _swap(false, 0);
        vm.warp(4600);
        escrow.finalize();
        (ServiceAccounting.Settlement memory result,) = escrow.previewSettlement();
        assertEq(result.qualifiedSeconds, 3000);
        assertEq(result.managerPayment, 9500e6);
        assertEq(result.platformFee, 500e6);
        assertEq(result.buyerRefund, 2000e6);
        uint256 idle0 = token0.balanceOf(address(vault));
        escrow.claimFor(PAYEE);
        escrow.claimFor(PLATFORM);
        escrow.claimFor(BUYER);
        assertEq(token0.balanceOf(address(vault)), idle0);
        assertEq(escrow.totalClaimed(), BUDGET);
    }

    function test_PreActivationAndCancellationAllowCapitalExit() public {
        _seed();
        vault.withdraw(1000, 1000);
        vm.prank(BUYER);
        escrow.fund();
        vault.unwind();
        vault.addLiquidity(-120, 120, 1e18);
        vm.prank(BUYER);
        escrow.cancelBeforeActivation();
        vault.unwind();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        assertEq(escrow.claimable(BUYER), BUDGET);
        vm.expectRevert(PillarVault.SetupClosed.selector);
        vault.addLiquidity(-120, 120, 1);
        _assertSettled();
    }

    function test_DepositAndWithdrawalRejectTransferTaxesAtomically() public {
        token1.setTaxed(true);
        uint256 before0 = token0.balanceOf(address(this));
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.deposit(10000, 10000);
        assertEq(token0.balanceOf(address(vault)), 0);
        assertEq(token0.balanceOf(address(this)), before0);
        token1.setTaxed(false);
        token0.setSenderTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.deposit(10000, 0);
        token0.setSenderTaxed(false);
        vault.deposit(10000, 10000);
        token1.setTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.withdraw(1000, 1000);
        assertEq(token0.balanceOf(address(vault)), 10000);
        token1.setTaxed(false);
        token0.setSenderTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.withdraw(1000, 0);
        token0.setSenderTaxed(false);
        token0.setReturnFalse(true);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(token0)));
        vault.withdraw(1000, 0);
        _assertSettled();
    }

    function test_NeedsInventoryRollsBackCoreRegistryAndTransfers() public {
        vault.deposit(1e20, 0);
        uint256 before0 = token0.balanceOf(address(vault));
        vm.expectPartialRevert(PillarVault.NeedsInventory.selector);
        vault.addLiquidity(-120, 120, 1e18);
        assertEq(token0.balanceOf(address(vault)), before0);
        assertEq(token0.balanceOf(address(core)), 0);
        assertEq(hook.getPositions()[0].range.liquidity, 0);
        assertEq(_liquidity(address(vault), -120, 120), 0);
        _assertSettled();
        vault.deposit(0, 1e20);
        vault.addLiquidity(-120, 120, 1e18);
        _assertSettled();
    }

    function test_CoreSettlementRejectsTaxAndRollsBackPositionAndClock() public {
        vault.deposit(1e20, 1e20);
        token1.setTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.addLiquidity(-120, 120, 1e18);
        assertEq(hook.getPositions()[0].range.liquidity, 0);
        assertEq(token0.balanceOf(address(vault)), 1e20);
        token1.setTaxed(false);
        vault.addLiquidity(-120, 120, 1e18);
        // Let the core's transfer complete so the vault must detect the extra sender debit itself.
        token1.mint(address(core), 1e20);
        token1.setSenderTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.unwind();
        assertEq(_liquidity(address(vault), -120, 120), 1e18);
        token1.setSenderTaxed(false);
        token1.setTaxed(true);
        vm.expectRevert(PillarVault.UnsupportedTransfer.selector);
        vault.unwind();
        token1.setTaxed(false);
        vault.unwind();
        _assertSettled();
    }

    function test_UnauthorizedPublicActionsAndCallbackReplaysFail() public {
        bytes[] memory calls = new bytes[](6);
        calls[0] = abi.encodeCall(vault.deposit, (1, 1));
        calls[1] = abi.encodeCall(vault.withdraw, (1, 1));
        calls[2] = abi.encodeCall(vault.unwind, ());
        calls[3] = abi.encodeCall(vault.collectFees, ());
        calls[4] = abi.encodeCall(vault.addLiquidity, (-120, 120, 1));
        calls[5] = abi.encodeCall(vault.bindEscrow, (address(escrow)));
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(BUYER);
            (bool ok, bytes memory reason) = address(vault).call(calls[i]);
            assertFalse(ok);
            assertEq(reason, abi.encodeWithSelector(PillarVault.Unauthorized.selector));
        }
        vm.expectRevert(PillarVault.InvalidCallback.selector);
        vault.unlockCallback("");
        vm.prank(address(core));
        vm.expectRevert(PillarVault.InvalidCallback.selector);
        vault.unlockCallback("");
        vm.expectRevert(PillarVault.AlreadyBound.selector);
        vault.bindEscrow(address(escrow));
        _seed();
        vm.prank(address(core));
        vm.expectRevert(PillarVault.InvalidCallback.selector);
        vault.unlockCallback(
            abi.encode(
                PillarVault.Operation.Add,
                abi.encode(ModifyLiquidityParams(-120, 120, 1e18, PositionRegistry.saltFor(-120, 120)))
            )
        );
    }

    function test_T20_LifecycleAndVaultActionsRejectDuringExternalUnlock() public {
        _seed();
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        _probeUnlock(address(escrow), abi.encodeCall(escrow.activate, ()), PillarHook.PoolManagerUnlocked.selector);
        _probeUnlock(address(vault), abi.encodeCall(vault.deposit, (1, 1)), PillarVault.PoolManagerUnlocked.selector);
        _probeUnlock(address(vault), abi.encodeCall(vault.withdraw, (1, 1)), PillarVault.PoolManagerUnlocked.selector);
        _probeUnlock(address(vault), abi.encodeCall(vault.unwind, ()), PillarVault.PoolManagerUnlocked.selector);
        _probeUnlock(address(vault), abi.encodeCall(vault.collectFees, ()), PillarVault.PoolManagerUnlocked.selector);
        _probeUnlock(
            address(vault), abi.encodeCall(vault.addLiquidity, (-120, 120, 1)), PillarVault.PoolManagerUnlocked.selector
        );
        escrow.activate();
        vm.warp(1600);
        _probeUnlock(address(hook), abi.encodeCall(hook.checkpoint, ()), PillarHook.PoolManagerUnlocked.selector);
        _probeUnlock(
            address(escrow), abi.encodeCall(escrow.terminateEarly, ()), PillarHook.PoolManagerUnlocked.selector
        );
        vm.warp(4600);
        _probeUnlock(address(escrow), abi.encodeCall(escrow.finalize, ()), PillarHook.PoolManagerUnlocked.selector);
        escrow.finalize();
        _assertSettled();
    }

    function test_T20_TokenCallbacksCannotReenterVaultOrActivateDuringWithdrawal() public {
        _seed();
        vm.prank(BUYER);
        escrow.fund();
        _setProbe(address(vault), abi.encodeCall(vault.withdraw, (1, 0)), false);
        vault.deposit(1000, 0);
        _assertProbe(PillarVault.OperationInProgress.selector);
        _setProbe(address(escrow), abi.encodeCall(escrow.activate, ()), false);
        vault.withdraw(1000, 0);
        _assertProbe(PillarHook.VaultOperationInProgress.selector);
        assertEq(uint256(escrow.state()), uint256(ServiceEscrow.State.Funded));
        token0.setReentry(address(0), "");
        escrow.activate();
        _assertSettled();
    }

    function test_T20_VaultSettlementRejectsNestedCallbacksAndLifecycle() public {
        vault.deposit(1e20, 1e20);
        bytes memory payload = abi.encode(
            PillarVault.Operation.Add,
            abi.encode(ModifyLiquidityParams(-120, 120, 1e18, PositionRegistry.saltFor(-120, 120)))
        );
        _setProbe(address(vault), abi.encodeCall(vault.unlockCallback, (payload)), true);
        vault.addLiquidity(-120, 120, 1e18);
        _assertProbe(PillarVault.InvalidCallback.selector);
        _setProbe(address(hook), abi.encodeCall(hook.checkpoint, ()), false);
        vault.addLiquidity(-120, 120, 1e18);
        _assertProbe(PillarHook.PoolManagerUnlocked.selector);
        _setProbe(address(vault), abi.encodeCall(vault.collectFees, ()), false);
        vault.unwind();
        _assertProbe(PillarVault.OperationInProgress.selector);
        _assertSettled();
    }

    function test_InvalidBindingsAndSetupBounds() public {
        Policy.Config memory defaultPolicy = Policy.defaults(hook);
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        new PillarVault(core, hook, address(0), address(this), defaultPolicy);
        IPoolManager other = IPoolManager(address(new PoolManager(address(this))));
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        new PillarVault(other, hook, address(this), address(this), defaultPolicy);
        PillarHook.Config memory unsupported = hook.getConfig();
        unsupported.tickSpacing = 10;
        vm.mockCall(address(hook), abi.encodeCall(hook.getConfig, ()), abi.encode(unsupported));
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        new PillarVault(core, hook, address(this), address(this), defaultPolicy);
        vm.clearMockedCalls();
        PillarVault unbound = new PillarVault(core, hook, address(this), address(this), defaultPolicy);
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        unbound.deposit(1, 1);
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        unbound.bindEscrow(address(escrow));
        vm.expectRevert(PillarVault.InvalidLiquidity.selector);
        vault.addLiquidity(-120, 120, 0);
        vm.expectRevert(PillarVault.InvalidLiquidity.selector);
        vault.addLiquidity(-120, 120, type(uint128).max);
        vm.expectPartialRevert(PillarVault.NeedsInventory.selector);
        vault.withdraw(1, 0);
        _assertSettled();
    }

    function test_T31_SealedUnwindDoesNotReadPriceForDepth() public {
        _activate();
        vm.warp(1600);
        escrow.terminateEarly();
        bytes32 slot0 = keccak256(abi.encode(key.toId(), StateLibrary.POOLS_SLOT));
        vm.mockCallRevert(address(core), abi.encodeWithSignature("extsload(bytes32)", slot0), "NO_DEPTH_READ");
        vault.unwind();
        assertEq(_liquidity(address(vault), -120, 120), 0);
        (, uint64 qualified) = hook.getClock();
        assertEq(qualified, 600);
        _assertSettled();
    }

    function test_T27_HookSelfCallsSkipCallbacksButVaultCallsRecordPositions() public {
        bytes memory args = abi.encode(core, address(this), key.currency0, key.currency1, PRICE);
        (, bytes32 salt) = HookMiner.find(address(this), 0x2fc0, type(SelfCallingHook).creationCode, args);
        SelfCallingHook selfCalling =
            new SelfCallingHook{salt: salt}(core, address(this), key.currency0, key.currency1, PRICE);
        selfCalling.bind(address(0xdead));
        PoolKey memory unsafeKey = PoolKey(key.currency0, key.currency1, 3000, 60, IHooks(address(selfCalling)));
        core.initialize(unsafeKey, PRICE);
        token0.mint(address(selfCalling), 1e20);
        token1.mint(address(selfCalling), 1e20);
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams(-120, 120, 1e18, PositionRegistry.saltFor(-120, 120));
        selfCalling.modify(unsafeKey, params);
        (uint128 owned,,) = core.getPositionInfo(unsafeKey.toId(), address(selfCalling), -120, 120, params.salt);
        assertEq(owned, 1e18);
        assertEq(selfCalling.calls(IHooks.beforeAddLiquidity.selector), 0);
        assertEq(selfCalling.calls(IHooks.afterAddLiquidity.selector), 0);
        params.liquidityDelta = -1e18;
        selfCalling.modify(unsafeKey, params);
        assertEq(selfCalling.calls(IHooks.beforeRemoveLiquidity.selector), 0);
        assertEq(selfCalling.calls(IHooks.afterRemoveLiquidity.selector), 0);
        _seed();
        assertEq(hook.getPositions()[0].range.liquidity, 1e18);
        assertGt(hook.previewCurrentDepth().capacity0, 0);
        vault.unwind();
        assertEq(hook.getPositions()[0].range.liquidity, 0);
        _assertSettled();
    }

    function testFuzz_T21_DepositPositionUnwindConservesCapital(uint128 rawLiquidity, uint24 rawWidth) public {
        uint128 liquidity = uint128(bound(rawLiquidity, 1e6, 1e22));
        int24 width = int24(int256(bound(rawWidth, 1, 100) * 60));
        uint256 initial0 = token0.balanceOf(address(this));
        uint256 initial1 = token1.balanceOf(address(this));
        vault.deposit(1e24, 1e24);
        vault.addLiquidity(-width, width, liquidity);
        assertEq(_liquidity(address(vault), -width, width), liquidity);
        _assertSettled();
        vault.collectFees();
        vault.unwind();
        vault.withdraw(token0.balanceOf(address(vault)), token1.balanceOf(address(vault)));
        // Core rounds add up and remove down; the single range leaves at most one raw unit per asset.
        assertLe(initial0 - token0.balanceOf(address(this)), 1);
        assertLe(initial1 - token1.balanceOf(address(this)), 1);
        assertEq(initial0, token0.balanceOf(address(this)) + token0.balanceOf(address(core)));
        assertEq(initial1, token1.balanceOf(address(this)) + token1.balanceOf(address(core)));
        _assertSettled();
    }
}
