// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PillarHook} from "./PillarHook.sol";
import {PillarVault} from "./PillarVault.sol";
import {ServiceEscrow} from "./ServiceEscrow.sol";
import {CuratorRegistry} from "./CuratorRegistry.sol";
import {FollowerBook} from "./FollowerBook.sol";
import {MandateTerms} from "./interfaces/IPillar.sol";

/// @notice Long-lived CREATE2 factory for Pillar mandate stacks.
/// One deployment serves unlimited mandates: each createMandate call produces a
/// fresh hook/vault/escrow/registry/follower-book kit at deterministic addresses.
/// The hook's permission bits are verified on-chain; salts are mined off-chain.
contract PillarFactory {
    using PoolIdLibrary for PoolKey;

    uint160 private constant REQUIRED_FLAGS = 0x2fc0;
    uint64 private constant MIN_DURATION = 60;
    uint64 private constant MAX_DURATION = 2_592_000;

    uint256 public mandateCount;
    mapping(uint256 => Mandate) public mandates;

    struct Mandate {
        address hook;
        address vault;
        address escrow;
        address registry;
        address followerBook;
        address manager;
        bytes32 poolId;
    }

    error InvalidMandate();
    error SaltMismatch();

    event MandateCreated(
        uint256 indexed mandateId,
        address indexed manager,
        address hook,
        address vault,
        address escrow,
        address registry,
        address followerBook,
        bytes32 poolId,
        bytes32 termsHash,
        bytes32 policyHash
    );

    /// @notice Create a complete mandate stack. `initCodes` order:
    /// [hook, vault, escrow, registry, followerBook]. `salts` order matches.
    function createMandate(
        bytes[5] calldata initCodes,
        bytes32[5] calldata salts,
        PoolKey calldata key,
        uint160 price,
        MandateTerms calldata terms,
        uint16 followerBps
    ) external returns (address hookAddress, address vaultAddress, address escrowAddress) {
        if (
            terms.manager == address(0) || terms.buyer == address(0) || terms.paymentToken.code.length == 0
                || terms.durationSeconds < MIN_DURATION || terms.durationSeconds > MAX_DURATION || terms.budget == 0
                || terms.metricVersion == bytes32(0)
        ) revert InvalidMandate();
        if (address(key.hooks) != _predict(initCodes[0], salts[0])) revert SaltMismatch();
        if (uint160(address(key.hooks)) & Hooks.ALL_HOOK_MASK != REQUIRED_FLAGS) revert InvalidMandate();
        if (Currency.unwrap(key.currency0) >= Currency.unwrap(key.currency1)) revert InvalidMandate();
        if (
            terms.paymentToken != Currency.unwrap(key.currency0) && terms.paymentToken != Currency.unwrap(key.currency1)
        ) {
            revert InvalidMandate();
        }

        uint256 mandateId = ++mandateCount;
        hookAddress = _create(initCodes[0], salts[0]);
        vaultAddress = _create(initCodes[1], salts[1]);
        escrowAddress = _create(initCodes[2], salts[2]);
        address registryAddress = _create(initCodes[3], salts[3]);
        address followerAddress = _create(initCodes[4], salts[4]);

        PillarHook hook = PillarHook(hookAddress);
        PillarVault vault = PillarVault(vaultAddress);
        ServiceEscrow escrow = ServiceEscrow(escrowAddress);
        CuratorRegistry registry = CuratorRegistry(registryAddress);
        FollowerBook follower = FollowerBook(followerAddress);

        if (
            hook.bootstrapper() != address(this) || vault.bootstrapper() != address(this)
                || address(hook) != address(key.hooks) || address(hook.poolManager()) == address(0)
                || PoolId.unwrap(terms.poolId) != PoolId.unwrap(key.toId())
        ) revert InvalidMandate();
        if (
            escrow.hook() != hookAddress || escrow.vault() != vaultAddress || terms.manager != escrow.getTerms().manager
        ) {
            revert InvalidMandate();
        }
        if (registry.recorder() != escrowAddress || address(follower.escrow()) != escrowAddress) {
            revert InvalidMandate();
        }

        hook.bind(vaultAddress, escrowAddress);
        vault.bindEscrow(escrowAddress);
        IPoolManager(address(hook.poolManager())).initialize(key, price);
        escrow.setRegistry(registryAddress);
        escrow.setFollowerRecipient(followerAddress, followerBps);

        mandates[mandateId] = Mandate({
            hook: hookAddress,
            vault: vaultAddress,
            escrow: escrowAddress,
            registry: registryAddress,
            followerBook: followerAddress,
            manager: terms.manager,
            poolId: PoolId.unwrap(key.toId())
        });
        emit MandateCreated(
            mandateId,
            terms.manager,
            hookAddress,
            vaultAddress,
            escrowAddress,
            registryAddress,
            followerAddress,
            PoolId.unwrap(key.toId()),
            escrow.termsHash(),
            vault.policyHash()
        );
    }

    function _create(bytes memory code, bytes32 salt) private returns (address created) {
        assembly ("memory-safe") { created := create2(0, add(code, 32), mload(code), salt) }
        if (created == address(0) || created.code.length == 0) revert InvalidMandate();
    }

    function _predict(bytes memory code, bytes32 salt) private view returns (address) {
        return
            address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(code))))));
    }
}
