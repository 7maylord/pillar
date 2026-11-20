# Pillar production implementation plan

Date: 2026-11-20  
Status: Approved for implementation. Phases 1 (versioned policy), 2
(manager-signed intents), 3 (strategy version migration) and 4 (on-chain curator
record) are locally verified; see [implementation status](IMPLEMENTATION_STATUS.md).
Supplements the
[improvement roadmap](PILLAR_IMPROVEMENT_ROADMAP.md) and the
[original specification](../PILLAR_README_PRD_TRD.md).

This document describes how to take Pillar from a locally verified prototype to
a production-ready system with curator-layer features. It is an execution plan,
not evidence: nothing here is complete until the corresponding acceptance
criteria are met and [implementation status](IMPLEMENTATION_STATUS.md) is
updated with test and review results.

## 1. Scope and principles

In scope: the existing hook/vault/escrow stack, a versioned policy, manager-signed
rebalance intents, an on-chain curator record, timelocked strategy migration,
and pro-rata follower shares.

Non-goals for this cycle:

- External price oracles and oracle-gated settlement.
- High-water-mark fees, streaming curator pay and performance-gated AUM.
- Curator marketplaces, elections, auctions, bonds or slashing.
- Per-follower position copying, external swap routing and ML strategies.

Principles:

1. Preserve the measured-service metric. No feature may change what counts as a
   qualifying second without a separate decision gate.
2. Default policy values reproduce current behavior, so the existing 102
   Solidity tests are a regression baseline rather than a rewrite.
3. Authorization lives on-chain. Relayers and keepers carry transactions, not
   trust.
4. Verifiability beats presentation. On-chain records are the source of truth;
   indexer and dashboard are derived views.
5. Every contract change ships with negative tests, updated ABIs, updated
   deployment/verification scripts and refreshed gas snapshots.

## 2. Target architecture

| Component | Change | Responsibility |
| --- | --- | --- |
| `Policy.sol` (new library) | Add | `Policy` struct, version, digest, default values, validation helpers |
| `PillarVault.sol` | Modify | Store policy instead of constants; EIP-712 rebalance path; migration entrypoints; share-book accounting hooks |
| `PillarHook.sol` / `ServiceEscrow.sol` | Modify | Emit settlement facts to the registry; expose active policy version |
| `CuratorRegistry.sol` (new) | Add | Append-only per-manager per-epoch records |
| `FollowerVault.sol` (new) | Add | ERC-20 pro-rata shares over the manager book, virtual-share protection, fair-value redemption |
| `PillarDeployer.sol` | Modify | Deploy and bind the new contracts atomically |
| `PillarLens.sol` | Modify | Expose mark-to-pool valuation used by redemption and migration |
| Backend | Modify | Index registry and policy events; sign-typed-data planner; curator API routes |
| Frontend | Modify | Leaderboard, policy display, signed-intent wallet flow, migration opt-out controls |
| Tooling | Modify | Deploy, verify, demo, ABI export and gas snapshot scripts |

## 3. Implementation phases

Each phase ends with the full existing suite green plus new tests. No phase may
be skipped; later phases depend on earlier ones.

### Phase 0 — Specification and parameter lock

Goal: remove design ambiguity before editing contracts.

Deliverables: exact `Policy` field list and limits; EIP-712 domain and typehash
definition; registry record schema; migration timelock and opt-out durations;
share-vault unit of account and inflation protection choice; threat model for
each new contract. Record every choice in this document before coding.

Acceptance: all open questions in section 7 resolved in writing; benchmarks from
roadmap sections 3–4 define the baseline numbers used later.

### Phase 1 — Versioned policy foundation

Goal: make current limits explicit, stored and versioned without changing
behavior.

Changes: add `Policy.sol`; replace the six `constant` bounds in `PillarVault`
with a stored immutable policy plus version; add `maxFractionMoved` and
`approvedPool`; derive `policyHash` from the struct; update deployer, manifest,
ABI export and verify scripts.

Acceptance: defaults reproduce all current validation tests; each new field has
boundary tests; the manifest exposes the active policy and version.

### Phase 2 — Manager-signed intents

Goal: remove the need to trust a keeper for rebalance authorization.

Changes: inherit OZ `EIP712` in `PillarVault`; add
`rebalanceWithSignature(plan, signature)`; verify manager, chain, contract,
policy version and nonce; reuse all existing plan checks; keep the operator path
as revocable fallback; backend planner emits typed data; frontend/CLI signing
flow.

Acceptance: valid signature executes; wrong signer/chain/version/nonce, expired
plan and tampered targets revert; relayer cannot change the plan; gas report
compares signed and operator paths.

### Phase 3 — Strategy version migration

Goal: upgrade policy safely without withdraw-and-redeposit.

Changes: `schedulePolicyUpdate(policy, delay)`, `optOut()`, `executeUpdate()` and
events in `PillarVault`; active-version lookup in hook/escrow/indexer; manifest
and terms verification handle versions; dashboard scheduling and opt-out UI.

Acceptance: early execution reverts; opt-out preserves the old policy and exit
rights; activation is atomic and auditable; settlement stays consistent across
versions.

### Phase 4 — On-chain curator track record

Goal: make manager performance attributable and independently verifiable.

Changes: `CuratorRegistry.sol` with append-only epoch records written by the
bound hook/escrow at settlement; indexer tables and API routes; dashboard
leaderboard driven by registry events; documentation separating measured records
from modelled benchmark results.

Acceptance: records cannot be rewritten or attributed to the wrong manager;
leaderboard is reproducible from chain events; mark-to-pool labels are explicit;
no external-price IL claim is made.

### Phase 5 — Follow-the-manager shares

Goal: let depositors follow one mandate pro rata.

Changes: `FollowerVault.sol` with ERC-20 shares, virtual-share protection,
pro-rata claim on the manager book, `previewDeposit`/`previewRedeem` via
`PillarLens`, manager and policy discovery via the registry; deploy/demo,
indexer and dashboard integration; negative tests for inflation, first depositor
and untrusted pricing.

Acceptance: two depositors hold proportional shares; a repair changes both pro
rata; redemption works while the manager is offline; migration and registry
expose the manager's active policy and record to followers.

### Phase 6 — Production hardening and release

Goal: make deployment safe, not merely functional.

Changes: independent security review and audit; invariant and fuzz expansion for
every new contract; gas and code-size review; mainnet/fork deployment rehearsal;
monitoring and alerting; documented upgrade and incident procedures; final
benchmark report reconciled with roadmap claims.

Acceptance: audit findings resolved or explicitly accepted; fork rehearsal
matches local behavior; all claims in README and roadmap are traceable to
evidence; no unlabeled modelled numbers in user-facing surfaces.

## 4. Feature specifications

### 4.1 Versioned policy

```
struct Policy {
    uint24 minWidth;
    uint24 maxWidth;
    uint24 maxCenterShift;
    uint24 maxTickDrift;
    uint64 cooldown;
    uint64 maxPlanLifetime;
    uint24 maxFractionMoved;   // basis points of book liquidity per epoch
    PoolId approvedPool;       // bound pool, not an arbitrary address
    uint32 version;
}
```

Validation reuses current `_validateTargets` and `canRebalance` logic with field
substitution. `policyHash = keccak256(abi.encode(policy))`. The deployer passes
the initial policy; the manifest records both hash and version.

### 4.2 Signed intents

Domain: `name = "PillarVault"`, `version = policy.version`, `chainId`,
`verifyingContract = address(vault)`. Typehash covers all `RebalancePlan`
fields plus nonce, policy version and approved pool. Signature recovery via OZ
`ECDSA`; manager authorization via the existing manager address. All current
plan checks execute after signature verification. The operator path remains for
local demo and emergency use and is revoked through the existing `setOperator`.

### 4.3 Curator registry

Record fields: manager, epoch, policy version, qualified seconds, mandated and
delivered targets, repairs attempted/succeeded, realised pool fees, capital
contributed, settlement reason. Writes are restricted to the bound hook/escrow;
the registry is append-only. The indexer derives a leaderboard view but never
writes to the registry.

### 4.4 Migration

Policy updates are scheduled with a timelock and an opt-out window. During the
window a depositor can exit at the old policy. Activation swaps the active
version atomically; escrow terms and manifest verification follow the active
version rather than a hardcoded value. Migration never moves arbitrary tokens
or executes external calldata.

### 4.5 Follower shares (approved design)

Chosen model: **native shares inside `PillarVault`**, not a separate wrapper.
Followers deposit the two pool assets directly and receive ERC-20 shares with a
virtual offset against first-depositor inflation. Their idle inventory is
tracked separately from manager capital, cannot be consumed by rebalances
without follower consent, and cannot be withdrawn by the manager.

The twist, agreed 2026-11-20:

1. **Consent-filtered following** — each follower signs EIP-712 limits (max tick
   shift, max fraction moved, approved pool) with the policy/signature machinery.
   A rebalance only commits a follower's idle inventory when the signed intent
   covers it; non-consenting followers keep their old range.
2. **Service-yield shares** — follower earnings come from the escrow's measured
   qualified seconds, distributed pro rata, with no AUM-based management fee.
   The manager's income remains service compensation, not a cut of idle capital.
3. **Reputation-gated capacity** — `CuratorRegistry` qualified seconds and
   repair success determine the maximum follower AUM a manager may accept.

Implementation slices: (1) share accounting and redemption; (2) consent-filtered
rebalance contributions; (3) yield distribution and registry-gated capacity.

EIP-170 forced a structural change: adding ERC-20 share accounting to
`PillarVault` pushed runtime bytecode to 34,688 bytes (limit 24,576). The
`via_ir` pipeline with `optimizer_runs = 1` keeps the vault at 22,977 bytes, and
shares live in a small sibling `FollowerBook` that holds its own assets. It is
not a manager wrapper and cannot impair vault capital, but it is not literally
inside the vault. Share accounting, service yield and registry-gated capacity
are implemented locally. Slice 2 (consent filtering) is not implemented and is
currently moot: follower assets are never committed to rebalances, so there is
no rebalance action to consent to. During a live service, exit is via
transferable shares; unconditional redemption follows settlement. This is not
marketed as guaranteed fair-value exit during an active mandate.

## 5. Cross-cutting work

- ABIs, manifest schema, deploy/verify/demo scripts and gas snapshots change in
  every phase that touches contracts.
- Indexer adds registry, policy and migration tables; API adds curator and policy
  endpoints; frontend adds leaderboard, policy display, signing and opt-out.
- Docs updated per phase: README, IMPLEMENTATION_STATUS, REBALANCING, SECURITY,
  GAS_REPORT, DEPENDENCIES and DEMO.
- CI runs forge from root with `--root contracts`, both independent app installs,
  Solidity/Node/browser suites, and the benchmark harness once available.

## 6. Production readiness

- Security: threat model per new contract; reentrancy and callback review;
  signature replay and domain separation review; share-inflation review; access
  control matrix.
- Testing: fuzz and invariant suites extended for policy, signatures, migration
  and shares. Medusa fuzzing is configured and green (30-second four-worker local
  campaign, ~10,000 calls, 24 tests, zero failures). Fork tests against real v4
  core and periphery and a deterministic demo covering every new flow remain in
  progress.
- Operations: deployment runbook, role and key management, keeper/relayer
  monitoring, registry and settlement alerting, incident and pause procedures.
- Upgrade policy: policy versions are the supported upgrade path; emergency
  changes require a documented process and cannot silently weaken bounds.

## 7. Open questions to resolve in phase 0

1. ~~Exact `maxFractionMoved` denominator~~ **Resolved:** idle inventory before
   the rebalance, in basis points; default 10,000 (100%) reproduces prior behavior.
2. ~~Timelock and opt-out durations, and who may schedule a migration~~
   **Resolved for this version:** the manager schedules with a 1-hour minimum
   and 30-day maximum delay; the opt-out window lasts until activation; update
   execution is permissionless once the timelock elapses.
3. Epoch boundary for the registry (service settlement, wall-clock, or both).
4. Share token unit of account and decimal offset.
5. Whether operator fallback remains enabled in production or is removed after
   signed intents are proven.

## 8. Definition of done

Everything in phases 0–6 is complete, all tests and benchmarks pass, gas and
code-size budgets are met, audit findings are resolved, deployment is rehearsed
on a fork, and every claim in user-facing documentation is backed by evidence
in `IMPLEMENTATION_STATUS.md`. Until then, existing and new features are
reported as locally verified prototype behavior, not production guarantees.
