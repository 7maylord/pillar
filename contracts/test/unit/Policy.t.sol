// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PillarHook} from "../../src/PillarHook.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract PolicyHarnessLocal is PillarVault {
    constructor(IPoolManager core, PillarHook hook, Policy.Config memory policy)
        PillarVault(core, hook, msg.sender, msg.sender, policy)
    {}

    function validate(Target[] calldata targets, int24 tick) external view {
        _validateTargets(targets, tick);
    }

    function checkFraction(uint256 before0, uint256 after0, uint256 before1, uint256 after1) external view {
        _checkFraction(before0, after0, before1, after1);
    }
}

contract PolicyTest is VaultFixture {
    function test_DefaultPolicyMatchesCurrentBounds() public {
        Policy.Config memory policy = vault.activePolicy();
        assertEq(policy.minWidth, 240);
        assertEq(policy.maxWidth, 12000);
        assertEq(policy.maxCenterShift, 600);
        assertEq(policy.maxTickDrift, 60);
        assertEq(policy.cooldown, 60);
        assertEq(policy.maxPlanLifetime, 60);
        assertEq(policy.maxFractionMoved, 10000);
        assertEq(policy.version, 1);
        assertEq(PoolId.unwrap(policy.approvedPool), PoolId.unwrap(key.toId()));
        assertEq(vault.policyHash(), Policy.digest(policy, vault.maxPositionLiquidity(), 60));
    }

    function test_InvalidPolicyIsRejected() public {
        Policy.Config memory policy = Policy.defaults(hook);
        policy.maxFractionMoved = 0;
        vm.expectRevert(Policy.InvalidPolicy.selector);
        new PillarVault(core, hook, address(this), address(this), policy);
    }

    function test_WrongApprovedPoolIsRejected() public {
        Policy.Config memory policy = Policy.defaults(hook);
        policy.approvedPool = PoolId.wrap(keccak256("other pool"));
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        new PillarVault(core, hook, address(this), address(this), policy);
    }

    function test_TargetBoundsComeFromPolicy() public {
        _seed();
        Policy.Config memory policy = Policy.defaults(hook);
        policy.minWidth = 600;
        PolicyHarnessLocal harness = new PolicyHarnessLocal(core, hook, policy);
        PillarVault.Target[] memory targets = new PillarVault.Target[](1);
        targets[0] = PillarVault.Target(-120, 120, 1e18);
        vm.expectRevert(PillarVault.InvalidTargets.selector);
        harness.validate(targets, 0);
    }

    function test_FractionMovedCeilingUsesPolicy() public {
        Policy.Config memory tight = Policy.defaults(hook);
        tight.maxFractionMoved = 50; // 0.5% of idle inventory
        PolicyHarnessLocal harness = new PolicyHarnessLocal(core, hook, tight);
        vm.expectRevert(PillarVault.ContributionExceeded.selector);
        harness.checkFraction(10_000, 9_900, 10_000, 10_000);
        harness.checkFraction(10_000, 9_950, 10_000, 10_000); // boundary is inclusive

        Policy.Config memory loose = Policy.defaults(hook);
        harness = new PolicyHarnessLocal(core, hook, loose);
        harness.checkFraction(10_000, 0, 10_000, 10_000); // 100% is the default ceiling
    }
}
