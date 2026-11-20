# Security model

Pillar P0 is a local prototype, not an audit or production deployment. Its
security boundary separates the buyer's fixed escrow budget from manager-owned
capital. Only the bound vault can own protected-pool positions; the operator can
submit a typed, bounded rebalance but cannot withdraw, redirect payments, change
roles, or call arbitrary targets.

The stateful campaign exercises swaps, valid repairs, deposits, checkpoints,
time, finalization, claims, and fee collection against the real PoolManager. In
128 runs × 64 calls it executed 8,192 successful handler calls with zero reverts.
It checks clock bounds, terminal immutability, budget liabilities, registry/core
agreement, position ownership/count, transient deltas, and token conservation.
Expected-revert attacks remain explicit tests rather than being hidden inside the
handler.

Key defenses include atomic binding and initialization, callback and PoolId
authentication, exact-transfer accounting, reentrancy guards, authenticated
PoolManager unlock payloads, a three-position cap, fixed rebalance bounds,
nonce/deadline/tick-drift checks, a cooldown, simulation before keeper broadcast,
a conservative inventory preflight with rounding headroom, and persistent pending-
transaction reconciliation. The preflight avoids known-impossible broadcasts; exact
contract simulation remains the authority for fees, rounding, and current state.

Residual risks:

- The metric certifies local pool-curve capacity, not external fair value or an
  all-in execution quote. Spot manipulation can still make locally valid depth
  economically irrelevant.
- A compromised operator cannot steal funds but can choose economically poor
  plans inside the fixed policy.
- Asset support assumes ordinary non-rebasing ERC-20 semantics. Transfer-tax and
  short-transfer behavior is rejected; a production asset allowlist is absent.
- The keeper is single-process prototype automation. Backend loss does not affect
  onchain settlement, but it can delay repairs.
- The Medusa campaign (`pnpm fuzz:medusa`) adds a second, independent stateful
  engine over the same real-core state machine: 30 seconds with four workers
  produced ~10,000 calls, 24 passing tests including the bool-returning
  `property_invariants`, and no violations. It is a local campaign, not a proof.
- Contracts and integer math have extensive tests but no independent audit,
  formal verification, mainnet-fork campaign, or production monitoring review.

Before real funds: obtain an independent audit, define and enforce an asset
allowlist, run longer invariant and fork campaigns, assess MEV/oracle policy,
review operational key custody, and rehearse incident recovery.
