// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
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
import {PillarHook} from "../PillarHook.sol";
import {PillarVault} from "../PillarVault.sol";
import {Policy} from "../libraries/Policy.sol";
import {ServiceEscrow} from "../ServiceEscrow.sol";
import {MandateTerms} from "../interfaces/IPillar.sol";
import {PositionRegistry} from "../libraries/PositionRegistry.sol";
import {AccountingToken} from "./AccountingToken.sol";

/// @notice Self-contained deployment fixture for Medusa (kept outside test/ so crytic-compile includes it).
abstract contract MedusaFixture is Test {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TransientStateLibrary for IPoolManager;

    uint160 internal constant PRICE = uint160(1 << 96);
    uint128 internal constant BUDGET = 12000e6;
    address internal constant BUYER = address(0xb0b);
    address internal constant PAYEE = address(0xcafe);
    address internal constant PLATFORM = address(0xfee);
    IPoolManager internal core;
    PillarHook internal hook;
    PillarVault internal vault;
    ServiceEscrow internal escrow;
    AccountingToken internal token0;
    AccountingToken internal token1;
    PoolSwapTest internal swaps;
    PoolKey internal key;

    function setUp() public virtual {
        vm.warp(100);
        core = IPoolManager(address(new PoolManager(address(this))));
        AccountingToken a = new AccountingToken();
        AccountingToken b = new AccountingToken();
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        token0.mint(address(this), 1e30);
        token1.mint(address(this), 1e30);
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
            PAYEE,
            PLATFORM,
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
        swaps = new PoolSwapTest(core);
        token0.approve(address(vault), type(uint256).max);
        token1.approve(address(vault), type(uint256).max);
        token0.approve(address(swaps), type(uint256).max);
        token1.approve(address(swaps), type(uint256).max);
        token0.mint(BUYER, BUDGET);
        vm.prank(BUYER);
        token0.approve(address(escrow), BUDGET);
    }

    function _seed() internal {
        vault.deposit(1e20, 1e20);
        vault.addLiquidity(-120, 120, 1e18);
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
    }

    function _liquidity(address owner, int24 lower, int24 upper) internal view returns (uint128 liquidity) {
        (liquidity,,) = core.getPositionInfo(key.toId(), owner, lower, upper, PositionRegistry.saltFor(lower, upper));
    }
}
