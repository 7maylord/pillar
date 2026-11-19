// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PillarHook} from "./PillarHook.sol";
import {PillarVault} from "./PillarVault.sol";
import {ServiceEscrow} from "./ServiceEscrow.sol";
import {MandateTerms} from "./interfaces/IPillar.sol";

/// @notice Local-only atomic bootstrap. Exact creation code is supplied as calldata to keep runtime bounded.
contract PillarDeployer {
    using PoolIdLibrary for PoolKey;
    address public immutable owner;
    IPoolManager public immutable poolManager;
    address public immutable token0;
    address public immutable token1;
    address public immutable paymentToken;
    error InvalidBootstrap();
    event StackDeployed(
        bytes32 indexed poolId, address hook, address vault, address escrow, bytes32 termsHash, bytes32 policyHash
    );

    constructor(IPoolManager core, address asset0, address asset1, address payment) {
        if (
            block.chainid != 31337 || address(core).code.length == 0 || asset0 >= asset1 || asset0.code.length == 0
                || asset1.code.length == 0 || (payment != asset0 && payment != asset1)
        ) revert InvalidBootstrap();
        owner = msg.sender;
        poolManager = core;
        token0 = asset0;
        token1 = asset1;
        paymentToken = payment;
    }

    function deploy(bytes[3] calldata initCodes, bytes32[3] calldata salts, PoolKey calldata key, uint160 price)
        external
        returns (address hookAddress, address vaultAddress, address escrowAddress)
    {
        if (msg.sender != owner || Currency.unwrap(key.currency0) != token0 || Currency.unwrap(key.currency1) != token1)
        {
            revert InvalidBootstrap();
        }
        hookAddress = _create(initCodes[0], salts[0]);
        vaultAddress = _create(initCodes[1], salts[1]);
        escrowAddress = _create(initCodes[2], salts[2]);
        PillarHook hook = PillarHook(hookAddress);
        PillarVault vault = PillarVault(vaultAddress);
        ServiceEscrow escrow = ServiceEscrow(escrowAddress);
        MandateTerms memory terms = escrow.getTerms();
        if (
            address(key.hooks) != hookAddress || address(hook.poolManager()) != address(poolManager)
                || hook.bootstrapper() != address(this) || vault.bootstrapper() != address(this)
                || terms.manager != owner || terms.paymentToken != paymentToken
        ) revert InvalidBootstrap();
        hook.bind(vaultAddress, escrowAddress);
        vault.bindEscrow(escrowAddress);
        poolManager.initialize(key, price);
        emit StackDeployed(
            PoolId.unwrap(PoolIdLibrary.toId(key)),
            hookAddress,
            vaultAddress,
            escrowAddress,
            escrow.termsHash(),
            vault.policyHash()
        );
    }

    function _create(bytes memory code, bytes32 salt) private returns (address created) {
        assembly ("memory-safe") { created := create2(0, add(code, 32), mload(code), salt) }
        if (created == address(0) || created.code.length == 0) revert InvalidBootstrap();
    }
}
