// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {MandateTerms} from "../../src/interfaces/IPillar.sol";
import {PositionRegistry} from "../../src/libraries/PositionRegistry.sol";
import {AccountingToken} from "./AccountingToken.sol";

abstract contract VaultFixture is Test, IUnlockCallback {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;

    uint160 constant PRICE = uint160(1 << 96);
    uint128 constant BUDGET = 12000e6;
    address constant BUYER = address(0xb0b);
    address constant PAYEE = address(0xcafe);
    address constant PLATFORM = address(0xfee);
    IPoolManager core;
    PillarHook hook;
    PillarVault vault;
    ServiceEscrow escrow;
    AccountingToken token0;
    AccountingToken token1;
    PoolSwapTest swaps;
    PoolKey key;
    bool probeSuccess;
    bytes probeReason;
    uint256 probeCount;

    function setUp() public virtual {
        vm.warp(100);
        core = IPoolManager(address(new PoolManager(address(this))));
        AccountingToken a = new AccountingToken();
        AccountingToken b = new AccountingToken();
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        token0.mint(address(this), 1e30);
        token1.mint(address(this), 1e30);
        _deploy(PAYEE, PLATFORM);
        swaps = new PoolSwapTest(core);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        token0.approve(address(swaps), type(uint256).max);
        token1.approve(address(swaps), type(uint256).max);
        // A pool asset is also the payment asset; the two custody domains must stay separate.
        token0.mint(BUYER, BUDGET);
        vm.prank(BUYER);
        token0.approve(address(escrow), BUDGET);
    }

    function _deploy(address managerPayee, address platformPayee) internal {
        PillarHook.Config memory config = PillarHook.Config(
            Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, PRICE, 1e15, 1e15, 100, 3600
        );
        (, bytes32 salt) = HookMiner.find(
            address(this), 0x2fc0, type(PillarHook).creationCode, abi.encode(core, address(this), config)
        );
        hook = new PillarHook{salt: salt}(core, address(this), config);
        vault = new PillarVault(core, hook, address(this), address(this), Policy.defaults(hook));
        key = PoolKey(config.currency0, config.currency1, 3000, 60, IHooks(address(hook)));
        MandateTerms memory terms = MandateTerms(
            BUYER,
            address(this),
            managerPayee,
            platformPayee,
            address(token0),
            BUDGET,
            3600,
            2000,
            1e15,
            1e15,
            100,
            500,
            hook.metricVersion(),
            key.toId()
        );
        escrow = new ServiceEscrow(terms, address(hook), address(vault), address(this));
        hook.bind(address(vault), address(escrow));
        vault.bindEscrow(address(escrow));
        core.initialize(key, PRICE);
    }

    function _seed() internal {
        vault.deposit(1e20, 1e20);
        vault.addLiquidity(-120, 120, 1e18);
        _assertSettled();
    }

    function _activate() internal {
        _seed();
        vm.prank(BUYER);
        escrow.fund();
        vm.warp(1000);
        escrow.activate();
    }

    function _swap(bool zeroForOne, int24 tick) internal {
        swaps.swap(
            key,
            SwapParams(zeroForOne, -int256(1e20), TickMath.getSqrtPriceAtTick(tick)),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        _assertSettled();
    }

    function _assertSettled() internal view {
        assertFalse(core.isUnlocked());
        assertFalse(vault.operationInProgress());
        assertEq(core.currencyDelta(address(vault), key.currency0), 0);
        assertEq(core.currencyDelta(address(vault), key.currency1), 0);
        assertEq(core.getNonzeroDeltaCount(), 0);
    }

    function _liquidity(address owner, int24 lower, int24 upper) internal view returns (uint128 liquidity) {
        (liquidity,,) = core.getPositionInfo(key.toId(), owner, lower, upper, PositionRegistry.saltFor(lower, upper));
    }

    function _probeUnlock(address target, bytes memory data, bytes4 expected) internal {
        bytes memory result = core.unlock(abi.encode(target, data));
        (bool ok, bytes memory reason) = abi.decode(result, (bool, bytes));
        assertFalse(ok);
        assertEq(reason, abi.encodeWithSelector(expected));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(core));
        (address target, bytes memory callData) = abi.decode(data, (address, bytes));
        (bool ok, bytes memory reason) = target.call(callData);
        return abi.encode(ok, reason);
    }

    // Token calls this test manager to exercise the real manager's privileges during a transfer callback.
    function probe(address target, bytes calldata data, bool asCore) external {
        require(msg.sender == address(token0) || msg.sender == address(token1));
        ++probeCount;
        if (asCore) vm.prank(address(core));
        (probeSuccess, probeReason) = target.call(data);
    }

    function _setProbe(address target, bytes memory data, bool asCore) internal {
        token0.setReentry(address(this), abi.encodeCall(this.probe, (target, data, asCore)));
    }

    function _assertProbe(bytes4 reason) internal view {
        assertGt(probeCount, 0);
        assertFalse(probeSuccess);
        assertEq(probeReason, abi.encodeWithSelector(reason));
    }
}
