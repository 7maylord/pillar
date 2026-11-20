// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PillarVault} from "../../src/PillarVault.sol";
import {Policy} from "../../src/libraries/Policy.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract MigrationTest is VaultFixture {
    function _next() internal view returns (Policy.Config memory next) {
        next = Policy.defaults(hook);
        next.version = 2;
        next.maxFractionMoved = 9000;
    }

    function test_ScheduleRequiresValidDelayVersionAndPolicy() public {
        Policy.Config memory next = _next();
        vm.expectRevert(PillarVault.InvalidDelay.selector);
        vault.schedulePolicyUpdate(next, 60);
        next.version = 1;
        vm.expectRevert(PillarVault.InvalidPolicyVersion.selector);
        vault.schedulePolicyUpdate(next, 3600);
        next = _next();
        next.maxFractionMoved = 0;
        vm.expectRevert(Policy.InvalidPolicy.selector);
        vault.schedulePolicyUpdate(next, 3600);
        next = _next();
        next.approvedPool = PoolId.wrap(keccak256("another pool"));
        vm.expectRevert(PillarVault.InvalidBinding.selector);
        vault.schedulePolicyUpdate(next, 3600);
    }

    function test_ExecutionRequiresTimelock() public {
        vault.schedulePolicyUpdate(_next(), 3600);
        vm.expectRevert(PillarVault.NoExecutableUpdate.selector);
        vault.executePolicyUpdate();
        assertEq(vault.activePolicy().version, 1);
    }

    function test_ExecutionAppliesPolicyAndDigest() public {
        Policy.Config memory next = _next();
        vault.schedulePolicyUpdate(next, 3600);
        vm.warp(block.timestamp + 3601);
        vault.executePolicyUpdate();
        assertEq(vault.activePolicy().version, 2);
        assertEq(vault.activePolicy().maxFractionMoved, 9000);
        assertEq(vault.policyHash(), Policy.digest(next, vault.maxPositionLiquidity(), 60));
        assertEq(vault.updateExecutableAt(), 0);
    }

    function test_OptOutBlocksExecution() public {
        vault.schedulePolicyUpdate(_next(), 3600);
        vault.optOutOfPolicyUpdate();
        assertTrue(vault.migrationOptedOut());
        vm.warp(block.timestamp + 3601);
        vm.expectRevert(PillarVault.UpdateOptedOut.selector);
        vault.executePolicyUpdate();
        assertEq(vault.activePolicy().version, 1);
    }

    function test_CancelClearsPendingUpdate() public {
        vault.schedulePolicyUpdate(_next(), 3600);
        vault.cancelPolicyUpdate();
        assertEq(vault.updateExecutableAt(), 0);
        vm.warp(block.timestamp + 3601);
        vm.expectRevert(PillarVault.NoExecutableUpdate.selector);
        vault.executePolicyUpdate();
    }

    function test_OnlyManagerCanScheduleOrOptOut() public {
        Policy.Config memory next = _next();
        vm.prank(address(0xdead));
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.schedulePolicyUpdate(next, 3600);
        vm.prank(address(0xdead));
        vm.expectRevert(PillarVault.Unauthorized.selector);
        vault.optOutOfPolicyUpdate();
    }

    function test_OnlyOnePendingUpdateIsAllowed() public {
        Policy.Config memory first = _next();
        Policy.Config memory second = _next();
        vault.schedulePolicyUpdate(first, 3600);
        vm.expectRevert(PillarVault.UpdatePending.selector);
        vault.schedulePolicyUpdate(second, 7200);
    }

    function test_ExecutionIsPermissionlessAfterTimelock() public {
        vault.schedulePolicyUpdate(_next(), 3600);
        vm.warp(block.timestamp + 3601);
        vm.prank(address(0xdead));
        vault.executePolicyUpdate();
        assertEq(vault.activePolicy().version, 2);
    }
}
