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
import {Policy} from "./libraries/Policy.sol";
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

    // Written only at construction. Component order matches createMandate.
    IPoolManager public poolManager;
    bytes32[5] public approvedCreationCodeHashes;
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
    error UnapprovedComponent(uint256 index);
    error UnknownMandate();
    error SupportAlreadyAttached();
    error Unauthorized();

    constructor(IPoolManager poolManager_, bytes32[5] memory approvedHashes) {
        if (address(poolManager_).code.length == 0) revert InvalidMandate();
        for (uint256 i; i < approvedHashes.length; ++i) {
            if (approvedHashes[i] == bytes32(0) || approvedHashes[i] == keccak256("")) revert UnapprovedComponent(i);
        }
        poolManager = poolManager_;
        approvedCreationCodeHashes = approvedHashes;
    }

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
    event SupportAttached(uint256 indexed mandateId, address registry, address followerBook);

    /// @notice Create a complete mandate stack using approved creation bytecode without constructor arguments. Only the
    /// named manager may create a mandate in their name, which stops third parties from writing records against them.
    /// Order:
    /// [hook, vault, escrow, registry, followerBook]. `salts` order matches.
    function createMandate(
        bytes[5] calldata creationCodes,
        bytes32[5] calldata salts,
        PoolKey calldata key,
        uint160 price,
        MandateTerms calldata terms,
        uint16 followerBps,
        Policy.Config calldata policy
    ) external returns (address hookAddress, address vaultAddress, address escrowAddress) {
        if (msg.sender != terms.manager) revert Unauthorized();
        if (
            terms.manager == address(0) || terms.buyer == address(0) || terms.paymentToken.code.length == 0
                || terms.durationSeconds < MIN_DURATION || terms.durationSeconds > MAX_DURATION || terms.budget == 0
                || terms.metricVersion == bytes32(0)
        ) revert InvalidMandate();
        for (uint256 i; i < creationCodes.length; ++i) {
            if (keccak256(creationCodes[i]) != approvedCreationCodeHashes[i]) revert UnapprovedComponent(i);
        }
        PillarHook.Config memory config = PillarHook.Config(
            key.currency0,
            key.currency1,
            key.fee,
            key.tickSpacing,
            price,
            terms.target0NetInput,
            terms.target1NetInput,
            terms.maxPriceMoveBps,
            terms.durationSeconds
        );
        bytes memory hookInit = bytes.concat(creationCodes[0], abi.encode(poolManager, address(this), config));
        if (address(key.hooks) != _predict(hookInit, salts[0])) revert SaltMismatch();
        if (PoolId.unwrap(terms.poolId) != PoolId.unwrap(key.toId())) revert InvalidMandate();
        if (uint160(address(key.hooks)) & Hooks.ALL_HOOK_MASK != REQUIRED_FLAGS) revert InvalidMandate();
        if (Currency.unwrap(key.currency0) >= Currency.unwrap(key.currency1)) revert InvalidMandate();
        if (
            terms.paymentToken != Currency.unwrap(key.currency0) && terms.paymentToken != Currency.unwrap(key.currency1)
        ) {
            revert InvalidMandate();
        }

        uint256 mandateId = ++mandateCount;
        hookAddress = _create(hookInit, salts[0]);
        vaultAddress = _create(
            bytes.concat(creationCodes[1], abi.encode(poolManager, hookAddress, terms.manager, address(this), policy)),
            salts[1]
        );
        escrowAddress = _create(
            bytes.concat(creationCodes[2], abi.encode(terms, hookAddress, vaultAddress, address(this))), salts[2]
        );
        address registryAddress = _create(bytes.concat(creationCodes[3], abi.encode(escrowAddress)), salts[3]);
        address followerAddress =
            _create(bytes.concat(creationCodes[4], abi.encode(key.currency0, key.currency1, escrowAddress)), salts[4]);

        PillarHook hook = PillarHook(hookAddress);
        PillarVault vault = PillarVault(vaultAddress);
        ServiceEscrow escrow = ServiceEscrow(escrowAddress);
        hook.bind(vaultAddress, escrowAddress);
        vault.bindEscrow(escrowAddress);
        poolManager.initialize(key, price);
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

    /// @notice Stage 1 of wallet-safe creation: hook, vault and escrow only.
    /// The registry and follower book are attached in a second transaction by
    /// `attachSupport`, keeping each transaction well below network gas caps.
    function createMandateCore(
        bytes[3] calldata creationCodes,
        bytes32[3] calldata salts,
        PoolKey calldata key,
        uint160 price,
        MandateTerms calldata terms,
        Policy.Config calldata policy
    ) external returns (address hookAddress, address vaultAddress, address escrowAddress) {
        if (msg.sender != terms.manager) revert Unauthorized();
        _validateInputs(creationCodes.length, key, terms);
        for (uint256 i; i < creationCodes.length; ++i) {
            if (keccak256(creationCodes[i]) != approvedCreationCodeHashes[i]) revert UnapprovedComponent(i);
        }
        bytes memory hookInit =
            bytes.concat(creationCodes[0], abi.encode(poolManager, address(this), _hookConfig(key, price, terms)));
        if (address(key.hooks) != _predict(hookInit, salts[0])) revert SaltMismatch();

        uint256 mandateId = ++mandateCount;
        hookAddress = _create(hookInit, salts[0]);
        vaultAddress = _create(
            bytes.concat(creationCodes[1], abi.encode(poolManager, hookAddress, terms.manager, address(this), policy)),
            salts[1]
        );
        escrowAddress = _create(
            bytes.concat(creationCodes[2], abi.encode(terms, hookAddress, vaultAddress, address(this))), salts[2]
        );
        PillarHook(hookAddress).bind(vaultAddress, escrowAddress);
        PillarVault(vaultAddress).bindEscrow(escrowAddress);
        poolManager.initialize(key, price);
        mandates[mandateId] = Mandate({
            hook: hookAddress,
            vault: vaultAddress,
            escrow: escrowAddress,
            registry: address(0),
            followerBook: address(0),
            manager: terms.manager,
            poolId: PoolId.unwrap(key.toId())
        });
        emit MandateCreated(
            mandateId,
            terms.manager,
            hookAddress,
            vaultAddress,
            escrowAddress,
            address(0),
            address(0),
            PoolId.unwrap(key.toId()),
            ServiceEscrow(escrowAddress).termsHash(),
            PillarVault(vaultAddress).policyHash()
        );
    }

    /// @notice Stage 2: attach the curator registry and follower book to a core mandate.
    function attachSupport(
        uint256 mandateId,
        bytes[2] calldata creationCodes,
        bytes32[2] calldata salts,
        PoolKey calldata key,
        uint16 followerBps
    ) external returns (address registryAddress, address followerAddress) {
        Mandate memory mandate = mandates[mandateId];
        if (mandate.escrow == address(0) || PoolId.unwrap(key.toId()) != mandate.poolId) revert UnknownMandate();
        // The follower split is the manager's own payment. Anyone else choosing it would let them
        // front-run this call and become the sole follower of a split the manager never offered.
        if (msg.sender != mandate.manager) revert Unauthorized();
        if (mandate.registry != address(0)) revert SupportAlreadyAttached();
        if (followerBps > 1000) revert InvalidMandate();
        for (uint256 i; i < creationCodes.length; ++i) {
            if (keccak256(creationCodes[i]) != approvedCreationCodeHashes[i + 3]) revert UnapprovedComponent(i + 3);
        }
        registryAddress = _create(bytes.concat(creationCodes[0], abi.encode(mandate.escrow)), salts[0]);
        followerAddress = _create(
            bytes.concat(
                creationCodes[1],
                abi.encode(Currency.unwrap(key.currency0), Currency.unwrap(key.currency1), mandate.escrow)
            ),
            salts[1]
        );
        ServiceEscrow escrow = ServiceEscrow(mandate.escrow);
        escrow.setRegistry(registryAddress);
        escrow.setFollowerRecipient(followerAddress, followerBps);
        mandates[mandateId].registry = registryAddress;
        mandates[mandateId].followerBook = followerAddress;
        emit SupportAttached(mandateId, registryAddress, followerAddress);
    }

    function _hookConfig(PoolKey calldata key, uint160 price, MandateTerms calldata terms)
        private
        pure
        returns (PillarHook.Config memory)
    {
        return PillarHook.Config(
            key.currency0,
            key.currency1,
            key.fee,
            key.tickSpacing,
            price,
            terms.target0NetInput,
            terms.target1NetInput,
            terms.maxPriceMoveBps,
            terms.durationSeconds
        );
    }

    function _validateInputs(uint256 codeCount, PoolKey calldata key, MandateTerms calldata terms) private view {
        if (
            codeCount == 0 || terms.manager == address(0) || terms.buyer == address(0)
                || terms.paymentToken.code.length == 0 || terms.durationSeconds < MIN_DURATION
                || terms.durationSeconds > MAX_DURATION || terms.budget == 0 || terms.metricVersion == bytes32(0)
        ) revert InvalidMandate();
        if (uint160(address(key.hooks)) & Hooks.ALL_HOOK_MASK != REQUIRED_FLAGS) revert InvalidMandate();
        if (Currency.unwrap(key.currency0) >= Currency.unwrap(key.currency1)) revert InvalidMandate();
        if (
            terms.paymentToken != Currency.unwrap(key.currency0) && terms.paymentToken != Currency.unwrap(key.currency1)
        ) revert InvalidMandate();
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
