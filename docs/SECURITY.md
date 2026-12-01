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

Settlement is not coupled to the curator registry. The escrow records the result with a
gas-capped low-level call whose return data is never copied, and emits `RegistryRecordFailed`
if it fails. A registry that reverts, burns gas or has no code (a manager outside the factory
flow can bind any address) therefore cannot strand the buyer's budget. Callers must supply
enough gas for the capped call, otherwise `finalize` reverts with `InsufficientGas`, so a
settler cannot skip a record by starving it. Four regression tests cover this.

Factory access control: `createMandate`, `createMandateCore` and `attachSupport` accept only the
mandate's named manager. Without this, a stranger could name a victim as manager and write cancelled
epochs into their curator record, copy a pending creation to squat its addresses, or front-run
`attachSupport` to fix the 10% follower split and enroll as its only follower. Regression tests cover
each case.

Residual risks:

- Follower capacity is a fixed 10,000 payment-token units per mandate. Each mandate has its own
  registry, which holds a record only after settlement, when enrollment is already closed, so
  reputation-based capacity growth cannot take effect. It needs a shared registry across mandates.
- A buyer who funds a factory mandate between its two creation transactions leaves the escrow
  unable to attach support (the follower split can be set only while unfunded). No funds are at
  risk, since the buyer can cancel, and the app blocks funding until support is attached.
- The keeper repairs only the reference mandate's vault; a factory mandate's manager (or an
  operator they set) repairs it from the dashboard.

- The metric certifies local pool-curve capacity, not external fair value or an
  all-in execution quote. Spot manipulation can still make locally valid depth
  economically irrelevant.
- A compromised operator cannot steal funds but can choose economically poor
  plans inside the fixed policy.
- Asset support assumes ordinary non-rebasing ERC-20 semantics. Transfer-tax and
  short-transfer behavior is rejected; a production asset allowlist is absent.
- The keeper runs from a cron-triggered route with no stored state; a missed or
  failed run does not affect onchain settlement, but it can delay repairs. It
  treats an unconfirmed transaction from its key (pending nonce ahead of latest)
  as blocking, and the cron route rejects callers without `CRON_SECRET`.
- The Medusa campaign (`pnpm fuzz:medusa`) adds a second, independent stateful
  engine over the same real-core state machine: 30 seconds with four workers
  produced ~10,000 calls, 24 passing tests including the bool-returning
  `property_invariants`, and no violations. It is a local campaign, not a proof.
- Contracts and integer math have extensive tests but no independent audit,
  formal verification, mainnet-fork campaign, or production monitoring review.

Before real funds: obtain an independent audit, define and enforce an asset
allowlist, run longer invariant and fork campaigns, assess MEV/oracle policy,
review operational key custody, and rehearse incident recovery.

## Factory and follower release checks, 25 November 2026

The current factory constructor pins a PoolManager and the creation-code hashes
of the hook, vault, escrow, curator registry, and follower book. Each issuance
checks all five hashes and constructs the constructor arguments on chain. A
component deployment or binding failure rolls back the issuance. The release
identity starts with the chosen factory address. The app and deployment
tooling compare its chain, runtime code, PoolManager, and approvals with the
release artifacts. The previously published Sepolia factory predates these checks.

Forge passed the original 135 named cases against the corrected release
in one run, and all 143 tests in 17 suites in a second run. Both used the
rebuilt artifacts, Foundry 1.5.1, Solidity 0.8.26, seed `0xd3e7`, 512 runs
per fuzz test, and 128 invariant sequences of 64 calls with zero reverts. A
pre-fix run exposed a test-driver error at an exact swap price boundary. Both
stateful drivers now compare the target and current square-root prices, with
a deterministic regression in `StackInvariant.t.sol`.

The added follower cases reconcile raw balances for funded expiry, unfunded
expiry, early termination with two holders, partial redemptions, and a buyer
who also receives manager, platform, and follower payments. A wallet can hold
all those entitlements. The book rejects its own address as a separate escrow
beneficiary because it only distributes the recorded follower allocation.

A local Anvil issuance through the app's mandate builder used 13,634,238 gas and
emitted the predicted hook, vault and escrow addresses. This receipt was
produced on disposable chain 31337. It establishes integration between the
release artifacts, API and factory.

On November 26, a fresh native Anvil run of `pnpm test:judge` confirmed 23
wallet transactions through the production frontend. A swap put the pool below
target for 120 seconds of a 3,600-second mandate. After the manager repaired
liquidity, settlement returned 400 of the buyer's 12,000 mock USDC. The
manager received 9,918, the platform received 580, and two followers claimed
1,102 in total yield and redeemed their principal. Each run saves the mined
receipts and payout amounts in `data/judge-*/receipts.json`. The Unichain
Sepolia factory was subsequently deployed in block 68,884,269 and passed the
same runtime and component checks on chain. The public judge lifecycle still
requires wallet signatures. [Factory receipt](https://sepolia.uniscan.xyz/tx/0x016777bbc03cb79686ad8afa019eb431a01f47bc30fbef2af7fe93a614523173)
