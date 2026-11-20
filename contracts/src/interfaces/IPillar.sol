// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {ServiceAccounting} from "../libraries/ServiceAccounting.sol";

struct MandateTerms {
    address buyer;
    address manager;
    address managerRecipient;
    address platformRecipient;
    address paymentToken;
    uint128 budget;
    uint64 durationSeconds;
    uint64 activationDeadline;
    uint128 target0NetInput;
    uint128 target1NetInput;
    uint16 maxPriceMoveBps;
    uint16 platformFeeBps;
    bytes32 metricVersion;
    PoolId poolId;
}

interface IPillarHook {
    function escrow() external view returns (address);
    function vault() external view returns (address);
    function start() external;
    function seal() external returns (uint64);
    function assertIdle() external view;
    function getClock() external view returns (ServiceAccounting.Clock memory clock, uint64 projectedSeconds);
}

interface IServiceEscrowBinding {
    function hook() external view returns (address);
    function vault() external view returns (address);
    function termsHash() external view returns (bytes32);
    function getTerms() external view returns (MandateTerms memory);
    function claimFor(address beneficiary) external;
    function registry() external view returns (address);
}

interface IPillarVaultState {
    function hook() external view returns (address);
    function escrow() external view returns (address);
    function manager() external view returns (address);
    function poolManager() external view returns (address);
    function operationInProgress() external view returns (bool);
    function rebalanceCount() external view returns (uint64);
    function policyVersion() external view returns (uint32);
}
