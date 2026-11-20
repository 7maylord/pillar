// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {PillarHook} from "../PillarHook.sol";

/// @notice Versioned, contract-enforced bounds for manager rebalance authority.
/// @dev Defaults reproduce the constants used before policy formalisation.
library Policy {
    uint24 internal constant DEFAULT_MIN_WIDTH = 240;
    uint24 internal constant DEFAULT_MAX_WIDTH = 12000;
    uint24 internal constant DEFAULT_MAX_CENTER_SHIFT = 600;
    uint24 internal constant DEFAULT_MAX_TICK_DRIFT = 60;
    uint64 internal constant DEFAULT_COOLDOWN = 60;
    uint64 internal constant DEFAULT_MAX_PLAN_LIFETIME = 60;
    uint24 internal constant DEFAULT_MAX_FRACTION_MOVED = 10_000; // basis points of idle balance
    uint32 internal constant INITIAL_VERSION = 1;
    uint24 internal constant MAX_BPS = 10_000;

    struct Config {
        uint24 minWidth;
        uint24 maxWidth;
        uint24 maxCenterShift;
        uint24 maxTickDrift;
        uint64 cooldown;
        uint64 maxPlanLifetime;
        uint24 maxFractionMoved;
        PoolId approvedPool;
        uint32 version;
    }

    error InvalidPolicy();

    /// @notice Default policy for the pool bound to a hook, used by tests and local deployment.
    function defaults(PillarHook hook) internal view returns (Config memory) {
        PillarHook.Config memory config = hook.getConfig();
        PoolKey memory key =
            PoolKey(config.currency0, config.currency1, config.fee, config.tickSpacing, IHooks(address(hook)));
        return Config({
            minWidth: DEFAULT_MIN_WIDTH,
            maxWidth: DEFAULT_MAX_WIDTH,
            maxCenterShift: DEFAULT_MAX_CENTER_SHIFT,
            maxTickDrift: DEFAULT_MAX_TICK_DRIFT,
            cooldown: DEFAULT_COOLDOWN,
            maxPlanLifetime: DEFAULT_MAX_PLAN_LIFETIME,
            maxFractionMoved: DEFAULT_MAX_FRACTION_MOVED,
            approvedPool: PoolIdLibrary.toId(key),
            version: INITIAL_VERSION
        });
    }

    /// @notice Rejects structurally invalid policies before they can constrain a vault.
    function validate(Config memory policy) internal pure {
        if (
            policy.minWidth == 0 || policy.minWidth > policy.maxWidth || policy.maxWidth == 0
                || policy.maxCenterShift == 0 || policy.maxTickDrift == 0 || policy.cooldown == 0
                || policy.maxPlanLifetime == 0 || policy.maxFractionMoved == 0 || policy.maxFractionMoved > MAX_BPS
                || policy.version == 0
        ) revert InvalidPolicy();
    }

    function digest(Config memory policy, uint128 maxPositionLiquidity, int24 tickSpacing)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(keccak256("PILLAR_RECENTER_V1"), policy, maxPositionLiquidity, tickSpacing));
    }
}
