// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CuratorRegistry} from "../../src/CuratorRegistry.sol";
import {ServiceEscrow} from "../../src/ServiceEscrow.sol";
import {ServiceAccounting} from "../../src/libraries/ServiceAccounting.sol";
import {VaultFixture} from "../fixtures/VaultFixture.sol";

contract RevertingRegistry {
    fallback() external {
        revert("no");
    }
}

contract GasBurningRegistry {
    fallback() external {
        while (true) {}
    }
}

contract CuratorRegistryTest is VaultFixture {
    event RegistryRecordFailed();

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

    function _settleWith(address registry_, bool expectFailure) internal returns (uint256 gasUsed) {
        escrow.setRegistry(registry_);
        _activate();
        vm.warp(1000 + 3600);
        if (expectFailure) {
            vm.expectEmit(address(escrow));
            emit RegistryRecordFailed();
        }
        uint256 before = gasleft();
        escrow.finalize();
        gasUsed = before - gasleft();
        assertTrue(escrow.isTerminal());
    }

    // A faulty registry must never trap the buyer's budget: settlement completes, claims pay out
    // exactly as they would with a healthy registry, and the failure is visible as an event.
    function test_RevertingRegistryCannotBlockSettlement() public {
        _settleWith(address(new RevertingRegistry()), true);
        (ServiceAccounting.Settlement memory settlement,) = escrow.previewSettlement();
        assertEq(escrow.claimable(escrow.getTerms().buyer), settlement.buyerRefund);
        assertEq(escrow.claimable(escrow.getTerms().managerRecipient), settlement.managerPayment);
    }

    function test_GasBurningRegistryIsBoundedByTheGasCap() public {
        uint256 used = _settleWith(address(new GasBurningRegistry()), true);
        assertLt(used, 1_000_000, "the registry could only burn its capped gas");
    }

    function test_RegistryWithoutCodeCannotBlockSettlement() public {
        _settleWith(address(0xBEEF), false);
        assertTrue(escrow.isTerminal());
    }

    // The record is best effort, but a settler must not be able to skip it by starving the call.
    function test_CallerCannotStarveTheRecord() public {
        CuratorRegistry registry = new CuratorRegistry(address(escrow));
        escrow.setRegistry(address(registry));
        _activate();
        vm.warp(1000 + 3600);
        (bool ok, bytes memory reason) = address(escrow).call{gas: 400_000}(abi.encodeCall(escrow.finalize, ()));
        assertFalse(ok);
        assertEq(bytes4(reason), ServiceEscrow.InsufficientGas.selector);
        assertFalse(escrow.isTerminal());
        escrow.finalize();
        assertEq(registry.count(address(this)), 1);
    }
}
