// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CuratorRegistry} from "../../src/CuratorRegistry.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract CuratorRegistryTest is VaultFixture {
    function _emptyInput() internal pure returns (CuratorRegistry.Input memory input) {
        input = CuratorRegistry.Input({
            manager: address(0),
            policyVersion: 1,
            qualifiedSeconds: 0,
            mandatedSeconds: 0,
            repairs: 0,
            managerPayment: 0,
            platformFee: 0,
            grossEarned: 0,
            reason: 0
        });
    }

    function test_OnlyRecorderCanWriteAndBindingIsOneTime() public {
        CuratorRegistry registry = new CuratorRegistry(address(escrow));
        vm.expectRevert(CuratorRegistry.Unauthorized.selector);
        registry.record(_emptyInput());
        vm.prank(address(0xdead));
        vm.expectRevert(ServiceEscrow.Unauthorized.selector);
        escrow.setRegistry(address(registry));
        escrow.setRegistry(address(registry));
        vm.expectRevert(ServiceEscrow.RegistryAlreadySet.selector);
        escrow.setRegistry(address(registry));
    }

    function test_SettlementWritesManagerRecord() public {
        CuratorRegistry registry = new CuratorRegistry(address(escrow));
        escrow.setRegistry(address(registry));
        _activate();
        vm.warp(1000 + 3600);
        escrow.finalize();
        assertEq(registry.count(address(this)), 1);
        CuratorRegistry.Record memory record = registry.latest(address(this));
        assertEq(record.manager, address(this));
        assertEq(record.policyVersion, 1);
        assertEq(record.mandatedSeconds, 3600);
        assertEq(record.reason, uint8(ServiceEscrow.State.Settled));
        assertTrue(record.qualifiedSeconds <= 3600);
        (, bool provisional) = escrow.previewSettlement();
        assertFalse(provisional);
        (ServiceAccounting.Settlement memory settlement,) = escrow.previewSettlement();
        assertEq(record.managerPayment, settlement.managerPayment);
        assertEq(record.platformFee, settlement.platformFee);
        assertEq(record.grossEarned, settlement.grossEarned);
    }
}
