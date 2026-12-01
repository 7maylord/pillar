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

    function _codes() private pure returns (bytes[5] memory) {
        return [
            type(PillarHook).creationCode,
            type(PillarVault).creationCode,
            type(ServiceEscrow).creationCode,
            type(CuratorRegistry).creationCode,
            type(FollowerBook).creationCode
        ];
    }

    function setUp() public {
        vm.warp(1000);
        core = IPoolManager(address(new PoolManager(address(this))));
        AccountingToken a = new AccountingToken();
        AccountingToken b = new AccountingToken();
        (token0, token1) = address(a) < address(b) ? (a, b) : (b, a);
        bytes[5] memory codes = _codes();
        bytes32[5] memory hashes;
        for (uint256 i; i < 5; ++i) {
            hashes[i] = keccak256(codes[i]);
        }
        factory = new PillarFactory(core, hashes);
    }

    struct Request {
        PoolKey key;
        Policy.Config policy;
        MandateTerms terms;
        bytes32[5] salts;
    }

    function _request(uint64 duration, uint256 budget) internal view returns (Request memory req) {
        PillarHook.Config memory config = PillarHook.Config(
            Currency.wrap(address(token0)), Currency.wrap(address(token1)), 3000, 60, PRICE, 1e15, 1e15, 100, duration
        );
        PoolKey memory key = PoolKey(config.currency0, config.currency1, 3000, 60, IHooks(address(0)));
        (address hook, bytes32 hookSalt) = HookMiner.find(
            address(factory), FLAGS, type(PillarHook).creationCode, abi.encode(core, address(factory), config)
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

        req = Request(
            key,
            policy,
            terms,
            [hookSalt, keccak256("VAULT"), keccak256("ESCROW"), keccak256("REGISTRY"), keccak256("FOLLOWER")]
        );
    }

    function _create(uint64 duration, uint256 budget) internal returns (PillarFactory.Mandate memory) {
        Request memory req = _request(duration, budget);
        factory.createMandate(_codes(), req.salts, req.key, PRICE, req.terms, 1000, req.policy);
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
        assertEq(address(PillarHook(first.hook).poolManager()), address(core));
        assertEq(address(PillarVault(first.vault).poolManager()), address(core));
        assertEq(address(FollowerBook(first.followerBook).token0()), address(token0));
        assertEq(address(FollowerBook(first.followerBook).token1()), address(token1));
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

    function test_StagedCreationProducesSameBoundStack() public {
        Request memory req = _request(180, 12000e6);
        bytes[5] memory codes = _codes();
        bytes[3] memory coreCodes = [codes[0], codes[1], codes[2]];
        bytes32[3] memory coreSalts = [req.salts[0], req.salts[1], req.salts[2]];
        factory.createMandateCore(coreCodes, coreSalts, req.key, PRICE, req.terms, req.policy);
        assertEq(factory.mandateCount(), 1);
        (address h, address v, address e, address r, address f,,) = factory.mandates(1);
        assertEq(r, address(0));
        assertEq(f, address(0));
        assertEq(uint160(h) & Hooks.ALL_HOOK_MASK, uint160(FLAGS));
        assertEq(PillarHook(h).bootstrapper(), address(factory));
        assertEq(ServiceEscrow(e).bootstrapper(), address(factory));

        bytes[2] memory supportCodes = [codes[3], codes[4]];
        bytes32[2] memory supportSalts = [req.salts[3], req.salts[4]];
        factory.attachSupport(1, supportCodes, supportSalts, req.key, 1000);
        (h, v, e, r, f,,) = factory.mandates(1);
        assertEq(CuratorRegistry(r).recorder(), e);
        assertEq(address(FollowerBook(f).escrow()), e);
        assertEq(address(FollowerBook(f).token0()), address(token0));
        assertEq(address(FollowerBook(f).token1()), address(token1));
        assertEq(ServiceEscrow(e).followerRecipient(), f);
        assertEq(ServiceEscrow(e).followerBps(), 1000);
        vm.expectRevert(PillarFactory.SupportAlreadyAttached.selector);
        factory.attachSupport(1, supportCodes, supportSalts, req.key, 1000);
    }

    function test_FactoryRejectsWrongSalt() public {
        Request memory req = _request(3600, 12000e6);
        req.salts[0] = keccak256("WRONG");
        bytes[5] memory codes = _codes();
        vm.expectRevert(PillarFactory.SaltMismatch.selector);
        factory.createMandate(codes, req.salts, req.key, PRICE, req.terms, 1000, req.policy);
    }

    function test_OnlyApprovedCreationCodeCanRegisterAtEverySlot() public {
        Request memory req = _request(3600, 12000e6);
        bytes[5] memory codes = _codes();
        for (uint256 i; i < codes.length; ++i) {
            bytes memory approved = codes[i];
            assertEq(factory.approvedCreationCodeHashes(i), keccak256(approved));
            codes[i] = bytes.concat(approved, hex"00");
            vm.expectRevert(abi.encodeWithSelector(PillarFactory.UnapprovedComponent.selector, i));
            factory.createMandate(codes, req.salts, req.key, PRICE, req.terms, 1000, req.policy);
            assertEq(factory.mandateCount(), 0);
            assertEq(address(req.key.hooks).code.length, 0);
            codes[i] = approved;
        }
    }

    function test_RejectedBindingDoesNotLeavePartialStack() public {
        Request memory req = _request(3600, 12000e6);
        req.policy.approvedPool = PoolId.wrap(bytes32(0));
        bytes[5] memory codes = _codes();
        vm.expectRevert(PillarFactory.InvalidMandate.selector);
        factory.createMandate(codes, req.salts, req.key, PRICE, req.terms, 1000, req.policy);
        assertEq(address(req.key.hooks).code.length, 0);
        assertEq(factory.mandateCount(), 0);
    }

    // Only the named manager may create a mandate in their name; otherwise anyone could write cancelled
    // epochs into a victim's curator record or front-run (and so squat) a pending creation.
    function test_OnlyTheNamedManagerCanCreateAMandate() public {
        Request memory req = _request(180, 12000e6);
        bytes[5] memory codes = _codes();
        bytes[3] memory coreCodes = [codes[0], codes[1], codes[2]];
        bytes32[3] memory coreSalts = [req.salts[0], req.salts[1], req.salts[2]];
        vm.startPrank(address(0xBAD));
        vm.expectRevert(PillarFactory.Unauthorized.selector);
        factory.createMandate(codes, req.salts, req.key, PRICE, req.terms, 1000, req.policy);
        vm.expectRevert(PillarFactory.Unauthorized.selector);
        factory.createMandateCore(coreCodes, coreSalts, req.key, PRICE, req.terms, req.policy);
        vm.stopPrank();
        assertEq(factory.mandateCount(), 0);
        factory.createMandateCore(coreCodes, coreSalts, req.key, PRICE, req.terms, req.policy);
        assertEq(factory.mandateCount(), 1);
    }

    // The follower split is the manager's own payment: a stranger who attaches support first would
    // choose it (up to 10%) and could then enroll as the only follower to collect it.
    function test_OnlyTheManagerCanAttachSupportAndChooseTheFollowerSplit() public {
        Request memory req = _request(180, 12000e6);
        bytes[5] memory codes = _codes();
        factory.createMandateCore(
            [codes[0], codes[1], codes[2]],
            [req.salts[0], req.salts[1], req.salts[2]],
            req.key,
            PRICE,
            req.terms,
            req.policy
        );
        bytes[2] memory supportCodes = [codes[3], codes[4]];
        bytes32[2] memory supportSalts = [req.salts[3], req.salts[4]];
        vm.prank(address(0xBAD));
        vm.expectRevert(PillarFactory.Unauthorized.selector);
        factory.attachSupport(1, supportCodes, supportSalts, req.key, 1000);
        (,,, address registry,,,) = factory.mandates(1);
        assertEq(registry, address(0), "a stranger's attempt attached nothing");
        factory.attachSupport(1, supportCodes, supportSalts, req.key, 0);
        (,, address escrow,,,,) = factory.mandates(1);
        assertEq(ServiceEscrow(escrow).followerBps(), 0, "the manager's own split stands");
    }
}
