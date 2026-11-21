// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {HookMiner} from "@uniswap/v4-periphery/src/utils/HookMiner.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {MandateTerms} from "../../src/interfaces/IPillar.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract SignedIntentHarness is PillarVault {
    constructor(
        IPoolManager core,
        PillarHook hook,
        address manager_,
        address bootstrapper_,
        Policy.Config memory policy
    ) PillarVault(core, hook, manager_, bootstrapper_, policy) {}
}

contract SignedIntentTest is VaultFixture {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    uint256 constant MANAGER_KEY = 0xA11CE;
    uint256 constant ATTACKER_KEY = 0xB0B;

    /// @notice A fresh bound stack whose manager is an EOA, so it can sign intents.
    function _signedStack(address manager_) internal returns (SignedIntentHarness) {
        return _signedStack(manager_, keccak256("signed-stack"), 1);
    }

    function _signedStack(address manager_, bytes32 discriminator, uint32 version)
        internal
        returns (SignedIntentHarness signedVault)
    {
        address bootstrapper = address(uint160(uint256(discriminator)));
        PillarHook.Config memory config =
            PillarHook.Config(key.currency0, key.currency1, 3000, 60, PRICE, 1e15, 1e15, 100, 3600);
        (, bytes32 salt) =
            HookMiner.find(bootstrapper, 0x2fc0, type(PillarHook).creationCode, abi.encode(core, bootstrapper, config));
        vm.prank(bootstrapper);
        PillarHook freshHook = new PillarHook{salt: salt}(core, bootstrapper, config);
        Policy.Config memory policy = Policy.defaults(freshHook);
        policy.version = version;
        signedVault = new SignedIntentHarness(core, freshHook, manager_, bootstrapper, policy);
        PoolKey memory freshKey = PoolKey(key.currency0, key.currency1, 3000, 60, IHooks(address(freshHook)));
        MandateTerms memory terms = MandateTerms(
            BUYER,
            manager_,
            PAYEE,
            PLATFORM,
            Currency.unwrap(key.currency0),
            BUDGET,
            3600,
            2000,
            1e15,
            1e15,
            100,
            500,
            freshHook.metricVersion(),
            freshKey.toId()
        );
        ServiceEscrow freshEscrow = new ServiceEscrow(terms, address(freshHook), address(signedVault), address(this));
        vm.prank(bootstrapper);
        freshHook.bind(address(signedVault), address(freshEscrow));
        vm.prank(bootstrapper);
        signedVault.bindEscrow(address(freshEscrow));
    }

    function _plan() internal view returns (PillarVault.RebalancePlan memory plan) {
        plan.nonce = 0;
        plan.deadline = uint64(block.timestamp + 60);
        (, plan.expectedTick,,) = core.getSlot0(key.toId());
        plan.maxTickDrift = 60;
        plan.targets = new PillarVault.Target[](1);
        plan.targets[0] = PillarVault.Target(-120, 120, 1e18);
        plan.maxAmount0 = type(uint256).max;
        plan.maxAmount1 = type(uint256).max;
    }

    function _sign(PillarVault vault, PillarVault.RebalancePlan memory plan, uint256 privateKey)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, vault.rebalancePlanDigest(plan));
        return abi.encodePacked(r, s, v);
    }

    function test_ValidSignaturePassesAuthorization() public {
        SignedIntentHarness vault = _signedStack(vm.addr(MANAGER_KEY));
        PillarVault.RebalancePlan memory plan = _plan();
        bytes memory signature = _sign(vault, plan, MANAGER_KEY);
        // Authorization succeeds; execution stops because the service clock is not started.
        vm.expectRevert(
            abi.encodeWithSelector(PillarVault.RebalanceUnavailable.selector, PillarVault.RebalanceStatus.NotActive)
        );
        vault.rebalanceWithSignature(plan, signature);
    }

    function test_WrongSignerIsRejected() public {
        SignedIntentHarness vault = _signedStack(vm.addr(MANAGER_KEY));
        PillarVault.RebalancePlan memory plan = _plan();
        bytes memory signature = _sign(vault, plan, ATTACKER_KEY);
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.rebalanceWithSignature(plan, signature);
    }

    function test_TamperedPlanIsRejected() public {
        SignedIntentHarness vault = _signedStack(vm.addr(MANAGER_KEY));
        PillarVault.RebalancePlan memory plan = _plan();
        bytes memory signature = _sign(vault, plan, MANAGER_KEY);
        plan.targets[0].liquidity = 2e18;
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.rebalanceWithSignature(plan, signature);
    }

    function test_SignatureIsBoundToPolicyVersion() public {
        address manager = vm.addr(MANAGER_KEY);
        SignedIntentHarness v1 = _signedStack(manager);
        SignedIntentHarness v2 = _signedStack(manager, keccak256("signed-stack-v2"), 2);
        PillarVault.RebalancePlan memory plan = _plan();
        assertNotEq(v1.rebalancePlanDigest(plan), v2.rebalancePlanDigest(plan));
        bytes memory signature = _sign(v1, plan, MANAGER_KEY);
        vm.expectRevert(PillarVault.Unauthorized.selector);
        v2.rebalanceWithSignature(plan, signature);
    }

    function test_DigestIsStable() public {
        SignedIntentHarness vault = _signedStack(vm.addr(MANAGER_KEY));
        PillarVault.RebalancePlan memory plan = _plan();
        assertEq(vault.rebalancePlanDigest(plan), vault.rebalancePlanDigest(plan));
        assertTrue(vault.REBALANCE_TYPEHASH() != bytes32(0));
    }

    function test_MigrationInvalidatesPreviouslySignedIntent() public {
        address manager = vm.addr(MANAGER_KEY);
        SignedIntentHarness vault = _signedStack(manager);
        PillarVault.RebalancePlan memory plan = _plan();
        bytes memory signature = _sign(vault, plan, MANAGER_KEY);
        Policy.Config memory next = vault.activePolicy();
        next.version = 2;
        vm.prank(manager);
        vault.schedulePolicyUpdate(next, 3600);
        vm.warp(block.timestamp + 3601);
        vault.executePolicyUpdate();
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.rebalanceWithSignature(plan, signature);
    }
}
