# Pillar implementation status

Source specification: `PILLAR_README_PRD_TRD.md`, version 1.0.

## M0 — Compatibility: verified

The exact PRD dependency set compiles with Solidity 0.8.26 / Cancun. A minimal
OZ-based hook deploys at a mined CREATE2 address against the real PoolManager.
All 13 integration tests and three bootstrap tests pass. See `docs/TEST_RESULTS.md`
for commands, versions, failures and evidence.

| Requirement | Status | Implementation / evidence | Scope |
| --- | --- | --- | --- |
| Section 15 dependency pins | verified | `dependencies.lock.json`, `contracts/scripts/bootstrap-deps.sh`; hash checks pass | Five direct dependencies plus imported Solmate revision |
| Section 15 compiler configuration | verified | `foundry.toml`, `remappings.txt`; 79-source compilation | One core graph; auto-remapping and FFI disabled |
| T-01 dependency/ABI smoke test | verified | `contracts/test/integration/Compatibility.t.sol`, `test_T01_*` | Real initialization, add/remove, zero-delta collection, exact-input/output swaps |
| T-02 hook address permissions | verified | `test_T02_*` | Seven flags, `0x2fc0`; incorrect flags rejected without validation bypass |
| T-03 initialization hijack | verified | `test_T03_*` | Fixture binding, caller, key and initial-price guards |
| T-04 callback authorization | verified | `test_T04_*` | All seven enabled callbacks reject direct callers and incorrect PoolIds |

These T-01–T-04 results were the **M0 fixture gate**, not final product acceptance.
The fixture has callback counters and no service accounting or fund custody.
The later product suites cover production vault/escrow bindings, terms-hash
validation, and atomic deployment. These acceptance tests also cover the actual
hook's initialization, binding, and callback authorization in the M2 suite.

## M1 — Measurement: verified

The bounded math and registry libraries are implemented under `contracts/src/libraries/`.
They are independently validated and connected to actual PoolManager callbacks by
`contracts/test/fixtures/MeasurementHook.sol`. See `docs/DEPTH_MATH.md` for rounding
proofs, input limits, source credits and test interpretation.

| Gate | Status | Implementation / evidence | Scope |
| --- | --- | --- | --- |
| T-06 registry integrity | verified | `PositionRegistry.sol`; `Measurement.t.sol` and `PositionRegistry.t.sol` | Three-position cap, salts, partial changes, zero-delta fee pokes, slot reuse and authoritative cache checks |
| T-07 constant-liquidity math | verified | `DepthMath.sol`, `contracts/scripts/depth-reference.py`, `DepthMath.t.sol` | Exact rational fixtures and high-precision WETH/USDC example |
| T-08 piecewise math | verified | Reference vectors and real-core integration tests | Overlap, adjacent ranges, both endpoint directions and first-gap stopping |
| T-09 numerical extremes | verified | Pure vectors, all 1,000 bps bounds, fuzz properties, max-liquidity core test | Price extremes, checked casts, tiny inputs and safe aggregate liquidity |
| T-10 core comparison | verified | `Measurement.t.sol`, including 512 randomized real-core cases | Both swap directions, fee-free net input, LP and protocol fee separation |
| T-32 token order reversal | verified | Reference vectors, real 6/18-decimal reversed-pair fixture, and integer UI orientation tests | M1 measurement plus M7 display conversion |

At the M1 gate: **31 Solidity tests passed**, including three fuzz properties at 512 runs
each; **118 reference vectors** regenerate exactly; **3 bootstrap tests pass**.

## M2 — Clock and escrow: verified

`PillarHook.sol` now integrates measurement, registry, immutable terms binding
and the authoritative service clock. `ServiceEscrow.sol` implements the funded
lifecycle, exact settlement and independent claims. See `docs/SERVICE_ACCOUNTING.md`.

| Gate | Status | Evidence in `Accounting.t.sol` / `ServiceAccounting.t.sol` |
| --- | --- | --- |
| T-11 clock transitions | verified | Exact 3,000-second vector through actual core modifications and swaps; randomized transitions |
| T-12 idle intervals | verified | Uncheckpointed projection, no-activity accrual and late finalization |
| T-13 same timestamp | verified | Add/remove sequences and repeated checkpoints cannot mint seconds |
| T-14 start/end | verified | No pre-start/post-end accrual, deadline edges, one activation, timestamp overflow protection |
| T-15 early termination | verified | 1,200-second exit with original denominator; 3,800 / 200 / 8,000 vector |
| T-16 conservation | verified | Exact normal payouts, tiny budgets, 512 randomized accounting cases |
| T-17 funding | verified | Exact buyer debit and escrow credit; one-time funding, incorrect bindings and tested transfer taxes rejected |
| T-18 claims | verified | Coincident recipients, reentrancy attempts, fixed destinations, repeat claims/finalization |
| T-19 isolated failures | verified | A blocked manager recipient leaves platform and buyer claims usable |

Additional regression coverage: actual hook binding/configuration/caller guards,
lifecycle attempts during real unlock, vault-operation guard, public swaps during a
shortfall, sealed-state recovery and excess-token recovery. M3 below adds the final
vault integration for T-20/T-25/T-31.

At the M2 gate: **57 Solidity tests passed**, five fuzz properties × 512 cases,
**118 independent depth vectors**, and **3 bootstrap tests**. Tests use the actual
hook, escrow and PoolManager with a **test-only** capital router/position owner.

## M3 — Vault integration: verified

`PillarVault.sol` owns the real core positions and holds idle inventory and
collected trading fees. The new stack tests use the actual hook, vault and escrow;
the older accounting fixture remains for isolated clock-transition regression tests.
See `docs/VAULT.md` for the API, custody rules and current limits.

| Gate | Status | Evidence in `Vault.t.sol` |
| --- | --- | --- |
| T-05 position authority | verified | Core positions belong to the vault; outside add/remove with spoofed hookData fail |
| T-20 locked/unlocked lifecycle | verified | Lifecycle and vault entrypoints reject during external unlock; real token callbacks cannot activate during withdrawal, nest operations or replay a consumed unlock callback |
| T-21 delta settlement | verified | Both transient deltas and global delta count return to zero; exact fees from core fee-growth accounting arrive once; 512 deposit/add/collect/unwind/withdraw conservation cases |
| T-25 principal exit | verified | Active withdrawal/unwind locked even after expiry until finalized; early termination allows exit despite blocked/unclaimed service payouts |
| T-27 self-call regression | verified | A deliberately unsafe test hook initiates real add/remove and receives zero callbacks; actual vault path updates the registry |
| T-31 sealed-state recovery | verified | Frozen clock/depth after exit; unwind succeeds with the external slot0 depth read deliberately made to revert |

Additional coverage includes exact normal/early settlement vectors through real
swaps, three-position fee collection/unwind, one-time binding, fixed destinations,
transfer-tax and false-return rejection, insufficient inventory rollback, and
escrow/vault separation when the payment token is also a pool asset.

At the M3 gate: **75 Solidity tests passed** across seven suites, six fuzz properties
× 512 cases, **118 independent depth vectors**, and **3 bootstrap tests**.
Runtime sizes: hook 16,406 bytes, vault 12,996 bytes, escrow 8,068 bytes.

## M4 — Active repair: verified

The vault now accepts typed absolute-liquidity plans from the manager or current
operator. The fixed `PILLAR_RECENTER_V1` policy uses the PRD defaults, including
tick spacing 60, width 240–12,000, maximum center shift 600, maximum drift 60, and
60-second cooldown/deadline horizon. All repairs require qualifying final depth.
See `docs/REBALANCING.md` for exact centering, boundary and nonce semantics.

| Gate | Status | Evidence in `Rebalance.t.sol` |
| --- | --- | --- |
| T-22 successful repair | verified | Actual operator remove/add restores shortfall and yields the exact 3,000-second payout vector; three-position replacement; internal credits fund replacement; 512 real repairs in both directions |
| T-23 failed repair | verified | Insufficient inventory, stale tick/nonce/deadline, cooldown, invalid targets, contribution/idle bounds and qualification failures revert; balances, clock, registry, core positions, nonce and cooldown stay unchanged |
| T-24 operator bounds | verified | Operator cannot withdraw, unwind, deposit, seed positions, change roles or activate/terminate; fees stay in vault; manager can disable/replace operator and invalidate prepared plans |

Additional checks cover inclusive exact wallet bounds, signed tick floor alignment,
usable global tick clamping in the shared validator, main-range centering, all
readiness statuses, nested rebalances and operator rotation during token callbacks.
Existing custody regressions still pass using a shared real-stack fixture.

Current total: **93 Solidity tests pass** across eight suites, seven fuzz properties
× 512 cases, **118 independent depth vectors**, and **3 bootstrap tests**.
Runtime sizes: hook 16,406 bytes, vault 20,434 bytes, escrow 8,068 bytes.

## M5 — Security and cost: verified

`contracts/test/invariant/StackInvariant.t.sol` runs 128 × 64 calls against the actual stack.
All 8,192 calls succeeded across swaps, repairs, deposits, checkpoints, time,
settlement, claims, and fee collection. The handler checks the section 16 clock,
liability, registry, ownership, position-count, transient-delta, and conservation
properties. Explicit attack/recovery cases remain in the integration suites.

`contracts/test/integration/Gas.t.sol` compares Pillar with a seven-flag minimal hook.
Incremental swap cost is 71,011–75,829 gas, below the documented 200,000-gas P0
budget. Operation snapshots and production bytecode sizes are in
`docs/GAS_REPORT.md`; residual risks and pre-production work are in
`docs/SECURITY.md`.

## M6 — Automation: verified

The Node backend provides canonical block/log persistence with rollback and replay,
replay-derived qualification intervals, block-consistent chain reads, every required read route, and a disabled-by-default
operator keeper. The keeper checks the exact operator key, readiness, gas price,
conservative removable/required inventory estimates with explicit rounding headroom,
exact simulation, and one persistent pending transaction per vault. T-28 changes a
canonical hash and proves rollback/replay; T-29 restarts with a pending transaction,
prevents planning/resubmission, then detects a nonce replacement. Expected healthy,
disabled, cooldown, terminal, and unavailable states exit without error or broadcast.

## M7 — Interface: verified

The Next.js App Router dashboard uses generated ABIs and indexed contract reads,
with essential direct-chain fallback. It shows immutable terms and verified token
addresses, directional depth, reversible price orientation and bounds, service
clock/timeline, positions/inventory/operator state, estimates/final claims, and
role-gated wallet actions for funding and management. Token amounts use bigint
formatting, and the management panel reports the keeper's actual per-token repair
deficit. Lifecycle controls use pinned chain time, expose public pre-activation
expiry, and only enable activation, early termination, or finalization inside their
contractual time windows. Claim reads and permissionless claim actions use the
immutable buyer, manager-recipient, and platform-recipient addresses rather than
assuming role and recipient identities coincide. Playwright reconciles the settled 9,500 USDC manager payment, 2,000
USDC refund, 3,000 qualified seconds, desktop rendering, and mobile usability.

## M8 — Reproducible demo: verified

`PillarDeployer` atomically creates and validates the hook/vault/escrow stack
from exact init code. `contracts/scripts/deploy-local.ts` mines the permissioned hook address,
deploys a real PoolManager and mock assets, seeds positions, funds the budget, and
writes the manifest. The deterministic demo uses a real swap for a 600-second
shortfall, rejects an oversized repair simulation, then has `Keeper.cycle()` plan,
simulate, persist, broadcast, and reconcile the real operator repair. It settles
3,000 qualified seconds to 9,500/500/2,000 USDC. Saved transaction hashes and
keeper evidence reconcile with the final chain in `pnpm test:e2e`.

## M9 — Submission: in_progress

README, credits, actual integration inventory, test evidence, screenshot, limits,
and a timed recording script are present. Local evidence is pinned to validated
source commit `664e88c`. The remaining items cannot be generated
inside the repository: a submitter must record and publicly host the required human-
narrated video and provide any external project/submission identifiers. No partner
integration, audit, testnet, or production claim is made.

## M10 — Versioned policy: locally verified

Phase 1 of the [production implementation plan](PRODUCTION_IMPLEMENTATION_PLAN.md)
is implemented locally. `contracts/src/libraries/Policy.sol` defines a versioned
`Policy.Config` with `minWidth`, `maxWidth`, `maxCenterShift`, `maxTickDrift`,
`cooldown`, `maxPlanLifetime`, `maxFractionMoved` and `approvedPool`.
`PillarVault` now stores the policy instead of compile-time constants, rejects
invalid policies and pools bound to another pool, derives `policyHash` from the
active policy, and enforces the idle-inventory contribution ceiling through
`_checkFraction`. Defaults reproduce the previous constants, so the original 102
Solidity tests still pass. Five new `test/unit/Policy.t.sol` tests cover the
default values and digest, invalid policies, wrong approved pools, policy-driven
target bounds and the fraction ceiling: 107 tests pass. ABIs, deployment args
and the manifest's policy hash were regenerated. No migration, signed-intent or
registry behavior is implemented yet.

## M11 — Manager-signed intents: locally verified

Phase 2 of the [production implementation plan](PRODUCTION_IMPLEMENTATION_PLAN.md)
is implemented locally. `PillarVault` inherits OpenZeppelin `EIP712`, exposes
`rebalancePlanDigest` and `REBALANCE_TYPEHASH`, and accepts
`rebalanceWithSignature(plan, signature)`. The domain binds the vault address,
chain ID and active policy version; signature recovery supports EOAs and
ERC-1271 via `SignatureChecker`. All existing plan checks run after
authorization, nonce replay is still prevented by `operationNonce`, and the
operator path remains available as a revocable fallback. The backend exposes
`rebalanceIntentTypedData` for off-chain signing. Five new
`test/unit/SignedIntent.t.sol` tests cover valid acceptance, wrong signer,
tampered plans, policy-version binding and digest stability; two new Node tests
verify the EIP-712 payload. 112 Solidity tests and 17 Node tests pass. Full
service execution of a signed repair is not yet demonstrated end to end; only
authorization is covered here.

## M12 — Strategy version migration: locally verified

Phase 3 of the [production implementation plan](PRODUCTION_IMPLEMENTATION_PLAN.md)
is implemented locally. `PillarVault` adds `schedulePolicyUpdate`,
`optOutOfPolicyUpdate`, `cancelPolicyUpdate` and permissionless
`executePolicyUpdate`. Updates require a version increment, a valid policy bound
to the same pool, and a delay between one hour and thirty days. The manager can
opt out during the pending window, which blocks activation. Activation atomically
replaces the stored policy, recomputes `policyHash`, and invalidates previously
signed rebalance intents because the EIP-712 version follows the active policy.
Nine new `test/unit/Migration.t.sol` tests and one signed-intent migration test
cover timelock, authorization, opt-out, cancellation, digest update and old
signature rejection. 121 Solidity tests and 17 Node tests pass. Full migration
between two live vault/hook stacks remains out of scope.

## M13 — On-chain curator record: locally verified

Phase 4 of the [production implementation plan](PRODUCTION_IMPLEMENTATION_PLAN.md)
is implemented locally. `CuratorRegistry.sol` stores append-only per-manager
records written only by the bound escrow at settlement. `ServiceEscrow` gains a
one-time manager-bound `setRegistry` and records qualified seconds, mandated
duration, cumulative successful repairs, manager/platform payments, gross
earnings, settlement reason and active policy version. `PillarVault` exposes
`rebalanceCount` and `policyVersion`. The indexer persists `Recorded` events,
the read API exposes `/curators` with per-manager aggregates, and the dashboard
shows the leaderboard. Two new Solidity tests and one Node API test pass;
123 Solidity tests and 18 Node tests pass overall. Registry deployment is bound
after the escrow rather than atomically in `PillarDeployer`, and IL versus an
external price is intentionally not recorded.

## M14 — Follower shares: locally verified (partial twist)

Phase 5 slice 1 and the service-yield part of slice 3 are implemented locally.
`FollowerBook.sol` issues pro-rata shares with a virtual offset, holds its own
two-token assets, and supports redemption after service settlement plus share
transfers during a live service. `ServiceEscrow` can route up to 10% of the
manager's measured service payment to a follower recipient;
`FollowerBook.pullYield`/`claimYield` distribute it pro rata. Shares live in a
sibling contract because inlining ERC-20 accounting exceeded EIP-170; the vault
is kept deployable with `via_ir` and `optimizer_runs = 1` (22,977-byte runtime).
Nine new Solidity tests pass; 132 Solidity tests and 18 Node tests pass overall.
`FollowerBook.capacity()` gates new deposits by the manager's latest verified
qualified seconds from the `CuratorRegistry`. Consent-filtered rebalance
contributions are specified but not implemented; follower assets are never
committed to rebalances, so consent filtering has no effect in this version.

## M15 — Medusa fuzzing: locally verified

Phase 6 fuzzing is set up. `medusa.json` targets `MedusaHandler`, a self-contained
harness under `contracts/src/medusa/` that reuses the real-core state machine and
exposes `fuzz*` actions plus a `property_invariants` property covering clock
bounds, sealed-state immutability, escrow solvency, position/registry agreement,
token conservation and follower-book accounting. `contracts/scripts/medusa.sh`
provisions a local `crytic-compile` venv (Medusa 1.3.1 requires >=0.4.2; the
system 0.3.10 panics) and runs the campaign. It is invoked locally with
`pnpm fuzz:medusa` and is not part of GitHub Actions. A 30-second four-worker run executed ~10,000 calls with zero
failures and 24 passing tests. Coverage reports are written under
`contracts/medusa-corpus/` and ignored by git. This is local evidence only.

## M16 — Backend ABI integration: verified

The backend consumes only ABIs generated from the current Solidity build:
`PillarHookAbi`, `PillarVaultAbi`, `ServiceEscrowAbi`, `PillarDeployerAbi`,
`PillarLensAbi`, `CuratorRegistryAbi` and `FollowerBookAbi`.
`pnpm abi:export` regenerates both app copies with no resulting diff. The chain
reader now reads follower-book shares, idle balances, pending yield and capacity
through `FollowerBookAbi` when the manifest includes a follower book, and the
read API exposes them at `/mandates/:escrow/followers`. Adding a reader test
brings the backend suite to 19 passing tests. Typecheck, tests and production
build pass from the repository root.

## Implementation decisions

- The current layout keeps the Foundry project under `contracts/` (`contracts/src/`, `contracts/test/`,
  `script/`, `contracts/scripts/`, `foundry.toml`, and `remappings.txt`), with pinned
  dependencies in the repository-root `lib/` resolved via `../lib`. The original
  Counter starter remains alongside Pillar.
- Forge 1.5.1 is the tested local and CI baseline, following the PRD's instruction
  to verify the installed toolchain rather than assuming its cited latest release.
- Forge's `--no-git` mode did not emit a lockfile; the explicit dependency lock
  records revisions and source hashes. No new git submodules were added.
- No economic, custody or metric requirement changed.
- The M0 fixture now accepts a pool fee so the M1 fixture can exercise both zero-fee
  and ordinary-fee pools; all M0 regression tests still pass. M1 uses production
  math/registry libraries. The separate M2 hook now supplies the service clock.
