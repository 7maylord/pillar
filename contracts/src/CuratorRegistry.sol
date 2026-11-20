// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Append-only, on-chain performance records for Pillar managers.
/// Records are written only by the bound escrow at settlement. Derived views
/// (leaderboards, indexes) must be reproducible from the emitted events.
contract CuratorRegistry {
    struct Input {
        address manager;
        uint32 policyVersion;
        uint64 qualifiedSeconds;
        uint64 mandatedSeconds;
        uint64 repairs;
        uint256 managerPayment;
        uint256 platformFee;
        uint256 grossEarned;
        uint8 reason;
    }

    struct Record {
        uint64 epoch;
        address manager;
        uint32 policyVersion;
        uint64 qualifiedSeconds;
        uint64 mandatedSeconds;
        uint64 repairs;
        uint256 managerPayment;
        uint256 platformFee;
        uint256 grossEarned;
        uint8 reason;
        uint64 recordedAt;
    }

    address public immutable recorder;
    uint64 public epoch;
    mapping(address => Record[]) private _records;

    error Unauthorized();
    error InvalidRecord();

    event Recorded(
        uint64 indexed epoch,
        address indexed manager,
        uint32 policyVersion,
        uint64 qualifiedSeconds,
        uint64 repairs,
        uint256 managerPayment,
        uint256 platformFee,
        uint8 reason
    );

    constructor(address recorder_) {
        if (recorder_ == address(0)) revert Unauthorized();
        recorder = recorder_;
    }

    function record(Input calldata input) external returns (uint64 epochId) {
        if (msg.sender != recorder || input.manager == address(0)) revert Unauthorized();
        epochId = ++epoch;
        _records[input.manager].push(
            Record({
                epoch: epochId,
                manager: input.manager,
                policyVersion: input.policyVersion,
                qualifiedSeconds: input.qualifiedSeconds,
                mandatedSeconds: input.mandatedSeconds,
                repairs: input.repairs,
                managerPayment: input.managerPayment,
                platformFee: input.platformFee,
                grossEarned: input.grossEarned,
                reason: input.reason,
                recordedAt: uint64(block.timestamp)
            })
        );
        emit Recorded(
            epochId,
            input.manager,
            input.policyVersion,
            input.qualifiedSeconds,
            input.repairs,
            input.managerPayment,
            input.platformFee,
            input.reason
        );
    }

    function count(address manager) external view returns (uint256) {
        return _records[manager].length;
    }

    function at(address manager, uint256 index) external view returns (Record memory) {
        return _records[manager][index];
    }

    function latest(address manager) external view returns (Record memory) {
        uint256 length = _records[manager].length;
        if (length == 0) revert InvalidRecord();
        return _records[manager][length - 1];
    }
}
