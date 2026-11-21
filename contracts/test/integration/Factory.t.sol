// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PillarFactory} from "../../src/PillarFactory.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {CuratorRegistry} from "../../src/CuratorRegistry.sol";
import {FollowerBook} from "../../src/FollowerBook.sol";
import {AccountingToken} from "../fixtures/AccountingToken.sol";
import {MandateTerms} from "../../src/interfaces/IPillar.sol";
import {Policy} from "../../src/libraries/Policy.sol";

contract FactoryTest is Test {
    using PoolIdLibrary for PoolKey;

    uint160 constant PRICE = uint160(1 << 96);
    uint160 constant FLAGS = 0x2fc0;
    IPoolManager core;
    PillarFactory factory;
    AccountingToken token0;
    AccountingToken token1;

    function setUp() public {
        vm.warp(1000);
        core = IPoolManager(address(new PoolManager(address(this))));
        AccountingToken a = new AccountingToken();
        AccountingToken b = new AccountingToken();
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        factory = new PillarFactory();
    }

    function _create(uint64 duration, uint256 budget) internal returns (PillarFactory.Mandate memory mandate) {
        PillarHook.Config memory config = PillarHook.Config(
            Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, PRICE, 1e15, 1e15, 100, duration
        );
        PoolKey memory key = PoolKey(config.currency0, config.currency1, 3000, 60, IHooks(address(0)));
        (, bytes32 hookSalt) = HookMiner.find(
            address(factory), FLAGS, type(PillarHook).creationCode, abi.encode(core, address(factory), config)
        );
        address hook = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(factory),
                            hookSalt,
                            keccak256(
                                abi.encodePacked(
                                    type(PillarHook).creationCode, abi.encode(core, address(factory), config)
                                )
                            )
                        )
                    )
                )
            )
        );
        key.hooks = IHooks(hook);
        PoolId poolId = key.toId();

        Policy.Config memory policy = Policy.Config({
            minWidth: 240,
            maxWidth: 12000,
            maxCenterShift: 600,
            maxTickDrift: 60,
            cooldown: 60,
            maxPlanLifetime: 60,
            maxFractionMoved: 10000,
            approvedPool: poolId,
            version: 1
        });

        MandateTerms memory terms = MandateTerms(
            address(this),
            address(this),
            address(this),
            address(0xbeef),
            address(token0),
            uint128(budget),
            duration,
            uint64(block.timestamp + 3600),
            1e15,
            1e15,
            100,
            500,
            keccak256("POOL_RELATIVE_NET_INPUT_V1"),
            poolId
        );

        bytes memory hookInit =
            abi.encodePacked(type(PillarHook).creationCode, abi.encode(core, address(factory), config));
        bytes memory vaultInit = abi.encodePacked(
            type(PillarVault).creationCode, abi.encode(core, hook, address(this), address(factory), policy)
        );
        bytes memory escrowInit = abi.encodePacked(
            type(ServiceEscrow).creationCode,
            abi.encode(terms, hook, address(uint160(uint256(keccak256("vault")))), address(factory))
        );
        // Recompute real preimages with CREATE2 addresses for vault/escrow.
        bytes32 vaultSalt = keccak256("VAULT");
        address vault = address(
            uint160(
                uint256(keccak256(abi.encodePacked(bytes1(0xff), address(factory), vaultSalt, keccak256(vaultInit))))
            )
        );
        bytes32 escrowSalt = keccak256("ESCROW");
        escrowInit =
            abi.encodePacked(type(ServiceEscrow).creationCode, abi.encode(terms, hook, vault, address(factory)));
        address escrow = address(
            uint160(
                uint256(keccak256(abi.encodePacked(bytes1(0xff), address(factory), escrowSalt, keccak256(escrowInit))))
            )
        );
        bytes32 registrySalt = keccak256("REGISTRY");
        bytes memory registryInit = abi.encodePacked(type(CuratorRegistry).creationCode, abi.encode(escrow));
        bytes32 followerSalt = keccak256("FOLLOWER");
        bytes memory followerInit =
            abi.encodePacked(type(FollowerBook).creationCode, abi.encode(token0, token1, escrow));

        bytes[5] memory inits = [hookInit, vaultInit, escrowInit, registryInit, followerInit];
        bytes32[5] memory salts = [hookSalt, vaultSalt, escrowSalt, registrySalt, followerSalt];
        factory.createMandate(inits, salts, key, PRICE, terms, 1000);
        (address h, address v, address e, address r, address f, address mgr, bytes32 pid) =
            factory.mandates(factory.mandateCount());
        return
            PillarFactory.Mandate({
                hook: h, vault: v, escrow: e, registry: r, followerBook: f, manager: mgr, poolId: pid
            });
    }

    function test_FactoryCreatesReusableMandates() public {
        PillarFactory.Mandate memory first = _create(3600, 12000e6);
        PillarFactory.Mandate memory second = _create(7200, 24000e6);
        assertEq(factory.mandateCount(), 2);
        assertNotEq(first.hook, second.hook);
        assertNotEq(first.vault, second.vault);
        assertNotEq(first.escrow, second.escrow);
        assertTrue(first.hook.code.length > 0);
        assertTrue(second.hook.code.length > 0);
        assertEq(uint160(first.hook) & Hooks.ALL_HOOK_MASK, uint160(FLAGS));
        assertEq(uint160(second.hook) & Hooks.ALL_HOOK_MASK, uint160(FLAGS));
        assertEq(PillarHook(first.hook).bootstrapper(), address(factory));
        assertEq(PillarVault(first.vault).bootstrapper(), address(factory));
        assertEq(ServiceEscrow(first.escrow).bootstrapper(), address(factory));
        assertEq(CuratorRegistry(first.registry).recorder(), first.escrow);
        assertEq(address(FollowerBook(first.followerBook).escrow()), first.escrow);
        assertEq(address(ServiceEscrow(first.escrow).registry()), first.registry);
        assertEq(ServiceEscrow(first.escrow).followerRecipient(), first.followerBook);
        assertEq(ServiceEscrow(first.escrow).followerBps(), 1000);
    }

    function test_FactoryRejectsWrongSalt() public {
        PillarHook.Config memory config = PillarHook.Config(
            Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, PRICE, 1e15, 1e15, 100, 3600
        );
        (, bytes32 hookSalt) = HookMiner.find(
            address(factory), FLAGS, type(PillarHook).creationCode, abi.encode(core, address(factory), config)
        );
        address hook = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(factory),
                            hookSalt,
                            keccak256(
                                abi.encodePacked(
                                    type(PillarHook).creationCode, abi.encode(core, address(factory), config)
                                )
                            )
                        )
                    )
                )
            )
        );
        PoolKey memory key = PoolKey(config.currency0, config.currency1, 3000, 60, IHooks(hook));
        MandateTerms memory terms = MandateTerms(
            address(this),
            address(this),
            address(this),
            address(0xbeef),
            address(token0),
            12000e6,
            3600,
            uint64(block.timestamp + 3600),
            1e15,
            1e15,
            100,
            500,
            keccak256("POOL_RELATIVE_NET_INPUT_V1"),
            key.toId()
        );
        bytes[5] memory inits;
        bytes32[5] memory salts;
        salts[0] = keccak256("WRONG");
        vm.expectRevert(PillarFactory.SaltMismatch.selector);
        factory.createMandate(inits, salts, key, PRICE, terms, 1000);
    }
}
