# Pillar

**Liquidity commitments, measured and settled on Uniswap v4.**

Combined README, Product Requirements Document (PRD), Technical Requirements Document (TRD), and Codex implementation plan.

| Field | Value |
| --- | --- |
| Working name | **Pillar**, formerly DepthLease |
| Document version | 1.0 |
| Research and design cutoff | 30 October 2026 |
| Target | UHI11 — Active Management & Curation |
| Delivery target | A working local prototype, meaningful tests, a basic dashboard, and a reproducible demonstration; testnet deployment is optional |
| Status | Implementation specification. Contracts, deployments, integrations, gas measurements, and audit results are **not yet delivered** by this document. |
| Product owner | Maylord |
| Implementation language | Solidity and TypeScript |

The new name combines measurable market depth with an explicit agreement. It is a working product name, not a trademark or domain-availability claim.

## Contents

1. [Instructions for Codex](#1-instructions-for-codex)
2. [Product, customer, and business model](#2-product-customer-and-business-model)
3. [Research findings and their consequences](#3-research-findings-and-their-consequences)
4. [Scope and product requirements](#4-scope-and-product-requirements)
5. [Architecture and ownership](#5-architecture-and-ownership)
6. [Mandate terms and lifecycle](#6-mandate-terms-and-lifecycle)
7. [Hook permissions and callback behavior](#7-hook-permissions-and-callback-behavior)
8. [Depth measurement specification](#8-depth-measurement-specification)
9. [Service-time accounting](#9-service-time-accounting)
10. [Escrow, payment, and refunds](#10-escrow-payment-and-refunds)
11. [Vault and active management](#11-vault-and-active-management)
12. [Interfaces, events, and errors](#12-interfaces-events-and-errors)
13. [Keeper and backend](#13-keeper-and-backend)
14. [Frontend requirements](#14-frontend-requirements)
15. [Repository, dependencies, and local setup](#15-repository-dependencies-and-local-setup)
16. [Tests and acceptance gates](#16-tests-and-acceptance-gates)
17. [Threat model and operating limits](#17-threat-model-and-operating-limits)
18. [Deployment and operations](#18-deployment-and-operations)
19. [Codex implementation milestones](#19-codex-implementation-milestones)
20. [Demo and Hookathon submission](#20-demo-and-hookathon-submission)
21. [Integrations and production roadmap](#21-integrations-and-production-roadmap)
22. [Decision register and remaining validation](#22-decision-register-and-remaining-validation)
23. [Sources](#23-sources)

## 1. Instructions for Codex

### 1.1 Build objective

Build a system where a treasury prepays a bounded service budget, a designated manager supplies its own liquidity capital, and a Uniswap v4 hook measures whether the managed positions satisfy two directional depth requirements over time. An escrow pays for qualifying time and refunds the unearned balance. A keeper demonstrates active range management when service deteriorates.

Treat this document as the implementation contract. Requirements described as **P0** are mandatory. **P1** features are subsequent work and must not quietly become prerequisites for P0.

Start with the actual PoolManager and real callbacks in local tests. Do not substitute a mock pool for the main integration tests. Do not start with a dashboard whose values are invented.

### 1.2 Hard implementation rules

- Keep the hook, capital vault, and service escrow separate. The hook must never initiate swaps or liquidity modifications itself.
- Preserve the exact P0 service definition: **conservative, fee-exclusive curve-input capacity within a terminal pool-price movement bound**. This is not a promise of external-market price fairness or an all-in execution quote.
- One pool, one manager/capital owner, one vault, one service mandate, and at most three live liquidity positions per deployed stack. Multiple stacks may coexist.
- Pool swaps are public. Liquidity modifications are restricted to the bound vault.
- All user funds and service accounting are onchain. The backend is replaceable and cannot determine payouts.
- P0 has no public deposit shares, no ERC-4626 vault, no arbitrary external swap router, no manager bond, no dynamic fee policy, and no token issuance.
- Use bounded calculations in callbacks. No quote-by-simulation, offchain API calls, unbounded tick scanning, token transfers, or rebalances inside swap callbacks.
- Do not use `tx.origin` for authorization. A hook's `sender` parameter identifies the immediate PoolManager caller, often a router, not necessarily the trader.
- Pin dependency commits and commit lockfiles. Do not mix parameter types from incompatible v4 revisions.
- Preserve third-party licenses and credit reused libraries. Newly written product logic must be distinguishable from templates and dependencies.
- Record implementation progress and unresolved issues in `docs/IMPLEMENTATION_STATUS.md`. Never mark a requirement complete without its acceptance evidence.
- Do not claim an integration, deployment, audit, test result, gas figure, or sponsor eligibility that has not been demonstrated.
- Work locally by default. Do not broadcast transactions, publish repositories, or use real funds merely because a deployment script exists.

### 1.3 Starting prompt

```text
Read PILLAR_README_PRD_TRD.md in full. Implement its P0 requirements in the
milestone order in section 19. Inspect the existing repository and its applicable
instructions first; preserve unrelated work. If the repository is empty, create
the layout specified here.

Begin by pinning the compatible dependency set and compiling a minimal valid
hook against a real local PoolManager. Then implement and independently validate
the depth math, service clock, escrow, and vault integration before the UI.

Keep contracts/, frontend/, and backend/ separate. Use the source document's
requirements and acceptance IDs in the implementation status file. Continue
through the complete local end-to-end demo. Report actual commands, results,
known limits, and remaining work. Do not replace missing implementation with
stubs or mock financial values. Do not add P1 features without finishing P0.
```

## 2. Product, customer, and business model

### 2.1 Problem

A token treasury can spend on incentives without knowing whether it purchased usable two-sided liquidity for the intended period. Deposited capital and advertised APR are incomplete measures: capital may sit outside the current trading range, cover only one direction, or disappear before it is useful.

Pillar makes the purchased service explicit. A treasury agrees on the capacity it wants, a maximum pool-price movement, a duration, and a budget. A manager decides how to allocate and rebalance its capital to deliver that service. The contract records fulfillment and settles the result.

### 2.2 Users

| Role | Need | P0 responsibility |
| --- | --- | --- |
| Treasury/buyer | Know what its service budget bought | Fund the mandate and receive the unearned refund |
| Manager/capital owner | Earn for maintaining liquidity | Supply both assets, manage positions, bear inventory and LP losses |
| Operator | Keep the strategy running | Submit bounded rebalances; cannot withdraw capital or redirect payments |
| Trader | Swap against available liquidity | Use a compatible router; no Pillar account required |
| Judge/observer | Verify the result | Inspect terms, depth, service time, events, tests, and settlement |

“Manager” is the concrete meaning of curator here. P0 deliberately uses one manager who owns the capital; a public vault with independent depositors requires another accounting and risk design.

### 2.3 Example purchase

Illustrative WETH/USDC mandate:

- Support at least 3 WETH of net curve input in the WETH-selling direction.
- Support at least 10,000 USDC of net curve input in the opposite direction.
- The terminal **canonical pool price** may move at most 100 basis points in either direction from its starting value.
- Service duration: 3,600 seconds in the local demonstration.
- Service budget: 12,000 mock USDC.
- Platform share: 500 basis points of earned service payment.

The quoted capacities exclude swap fees, protocol fees, gas, and changes caused by transactions ahead of a trader. Both requirements must hold simultaneously. The frontend must show the exact units and definition.

### 2.4 Value proposition and revenue

P0 implements one monetization mechanism: an immutable percentage of **earned** service payments, defaulting to 5%. The buyer's budget includes that fee. Unearned budget incurs no platform fee.

Do not implement the previously discussed fixed monthly subscription in the contracts. It is a possible later commercial arrangement, not validated pricing. Manager trading fees remain with the vault and are separate from the service payment.

Commercial validation must ask treasuries whether they would fund a pilot, what metric they would accept, how much outside-price protection they require, and whether the extra gas is worth direct contract settlement. Historical market-making contracts establish that depth services have buyers; they do not establish product-market fit for Pillar.

### 2.5 Success criteria

- All acceptance tests in section 16 pass against the actual pinned core implementation.
- A reproducible scenario demonstrates qualifying depth, a shortfall, a successful active rebalance, and exact payment/refund amounts.
- The dashboard values reconcile with contract reads and event replay.
- Ordinary swaps are not rejected simply because the service requirement is unmet.
- Every loop affecting swap gas has a fixed small bound.
- The demonstration distinguishes service earnings from trading fees, principal, and LP profit/loss.

## 3. Research findings and their consequences

### 3.1 Prior art and honest positioning

| Evidence | Implication for Pillar |
| --- | --- |
| A funded 2024 dYdX programme specified depth bands, at least 95% uptime, and monthly payments contingent on service delivery. [S1] | Buying depth and uptime is an established commercial pattern. |
| Vega's published specification measures time meeting liquidity commitments and applies fee penalties. [S2] | Do not claim to invent onchain liquidity SLAs or time-based accountability. |
| Merkl computes exhaustive time-weighted contributions offchain and publishes claimable rewards onchain. [S3] | Do not characterize alternatives as crude snapshots. Demonstrate why direct enforcement and settlement are worth their cost. |
| Tokemak described a DAO marketplace for renting liquidity. [S4] | “Liquidity rental” alone is not the original contribution. Treat the cited page as a published design, not proof of current deployment. |

The proposed contribution is a bounded v4 implementation that combines an explicit concentrated-liquidity service definition, event-driven measurement, active management, and funded settlement. Exact global novelty has not been established.

### 3.2 Current v4 mechanics that change the design

The hook belongs to the PoolKey and cannot be attached to an already existing pool. Deploy a dedicated pool. Hook permissions are encoded in the hook address. [S5]

Core skips callbacks when the hook itself initiates the corresponding action. Consequently, use a separate vault as the PoolManager caller and position owner. [S6]

Liquidity ownership is tracked by owner, range, and salt. StateLibrary provides the authoritative reads; do not equate a vault's ERC-20 balance with deployed depth. [S7]

PoolManager uses unlock/callback accounting. All currency deltas must be resolved before the unlock finishes. P0 uses direct core positions, not PositionManager NFTs. [S8]

An important version trap: the original `v4.0.0` tag and newer hook packages do not necessarily expose operation parameter types at the same import path. The verified OpenZeppelin baseline in section 15 imports `SwapParams` and `ModifyLiquidityParams` from `types/PoolOperation.sol`. Use its coherent dependency set and prove it compiles. [S9]

### 3.3 Sponsor and automation findings

The supplied Request for Hooks Notion URL was inaccessible to the research tool. Current UHI11 sponsor eligibility and addresses were not independently confirmed. The user's supplied judging rules and theme are the planning basis; do not invent a sponsor roster. [S10]

Current Reactive documentation distinguishes its newer Omni interfaces from legacy RVM interfaces. The callback authentication and callback-request APIs differ. This makes copying an old workshop contract without pinning its network and library unsafe. Reactive is a P1 option, not a P0 dependency. [S11]

### 3.4 Evidence categories

- **Verified external fact:** behavior supported by linked official documentation or inspected source.
- **Design decision:** a requirement chosen in this document, not an existing v4 feature.
- **Hypothesis:** pricing, customer adoption, and expected economic improvement.
- **Implementation gate:** something Codex must still compile, measure, deploy, or test.

The design below is a specification, not an audit or an assertion that the future contracts are correct.

## 4. Scope and product requirements

### 4.1 P0 scope

| ID | Requirement | Acceptance |
| --- | --- | --- |
| FR-01 | Immutable terms for one mandate | No party changes targets, duration, fee, token, or recipients after deployment |
| FR-02 | Exact buyer funding | Budget received in full; no fee-on-transfer short funding |
| FR-03 | Explicit manager activation | Only the selected manager starts a funded, qualifying mandate before its deadline |
| FR-04 | Two-direction depth calculation | Correct raw-unit capacities for both directions and token orderings |
| FR-05 | Time-based fulfillment | Qualifying duration follows the state-transition rules in section 9 |
| FR-06 | Permissioned liquidity | Only the designated vault can modify liquidity in this pool |
| FR-07 | Public swaps | Supported swaps execute even while fulfillment is false |
| FR-08 | Active range management | Operator performs a real bounded remove/add rebalance through core |
| FR-09 | Escrow settlement | Earned payment, fee, and refund sum exactly to the funded budget |
| FR-10 | Early exit | Manager can stop service, forfeit future accrual, and recover its capital |
| FR-11 | Independent payout claims | A failing recipient does not block another recipient's claim |
| FR-12 | Observable operation | Events and views expose terms, positions, current depth, accrual, and final settlement |
| FR-13 | Local demonstration | One script reproduces the complete scenario on Anvil |
| FR-14 | Honest interface | Clearly distinguish current measurements, projected accrual, final settlement, and mock assets |

### 4.2 P1 and excluded work

Defer public LP shares, multi-manager auctions, several simultaneous leases per pool, transferable service claims, permissionless strategy selection, bonds/slashing, price-fairness certification, external inventory swaps, dynamic fees, cross-chain capital, and production deployments.

P0 measures the liquidity supplied by the designated vault. Letting unrelated LPs join would change attribution and could let the manager earn against someone else's capital. Do not loosen this restriction without redesigning the metric.

### 4.3 Service limits visible to buyers

This first contract buys availability of specified **local pool curve capacity**. It does not guarantee volume, external fair value, asset appreciation, routing adoption, guaranteed fills, or profitability. Blockchain outages and sequencer behavior are not independently measured by this timestamp-based metric.

These limits are central to the product definition. They must appear in mandate review and the README, not be hidden in a final disclaimer.

## 5. Architecture and ownership

```mermaid
flowchart TD
    E["Service escrow"] -->|"Start or seal service clock"| H["Pillar hook"]
    V["Capital vault"] -->|"Unlock and modify positions"| P["PoolManager"]
    P -->|"Before and after callbacks"| H
    H -->|"Read pool and position state"| P
    K["Keeper"] -->|"Bounded rebalance plan"| V
```

| Component | Owns | Must not do |
| --- | --- | --- |
| `PillarHook` | Range registry, depth state, service clock | Hold service budgets, perform swaps, rebalance, or transfer tokens in callbacks |
| `PillarVault` | Manager capital, core positions, collected trading fees | Spend escrow, pay arbitrary recipients, or execute arbitrary external calldata |
| `ServiceEscrow` | Buyer budget and fixed payout entitlements | Reprice terms or edit measured fulfillment |
| `PillarDeployer` | Atomic bootstrap only | Retain upgrade or fund-seizure powers |
| Backend/keeper | Derived event data and an operator key | Invent settlement data or control withdrawal destinations |
| Frontend | Read models and transaction preparation | Custody keys or treat indexed history as final financial truth |

P0 contracts are non-upgradeable. The manager and capital owner are the same address. Buyer, manager payout address, and platform recipient are fixed in the escrow. Operator replacement is allowed by the manager because it changes transaction authority, not economic terms.

### 5.1 Atomic deployment and binding

Deploy the hook with immutable PoolManager, currency addresses, fee, tick spacing, initial price, metric targets, price-movement bound, original duration, and authorized bootstrapper. Compute its PoolId inside construction from the expected key using `address(this)` as the hook address.

Do not pass the hook's predicted address or a hash containing that address back into its own CREATE2 constructor arguments; this creates a circular address-mining dependency. Compute the full mandate terms hash after the hook address is known. During one-time binding, validate the escrow's PoolId and metric/duration fields against the hook configuration, then store the same complete terms hash in the hook. Those bindings and that hash become immutable in behavior once set.

In a single bootstrap transaction:

1. Deploy the correctly mined hook address.
2. Deploy the vault with its manager, hook, PoolManager, and fixed strategy-policy limits.
3. Deploy the escrow with its immutable terms and the hook/vault addresses.
4. Bind vault and escrow into the hook exactly once; bind escrow into the vault exactly once.
5. Initialize the expected pool at the exact configured initial price.
6. Emit all addresses, PoolId, terms hash, configuration hash, and code version identifiers.

Binding is callable only by the bootstrapper and cannot be repeated. Reject initialization before binding, by another caller, for another key, or at another initial price. The hook's initialization callback is needed for these checks. The P0 bootstrapper is restricted to its authorized deployment operator; it is not an open marketplace factory accepting arbitrary unreviewed contract implementations.

Do not put a self-calling initialization function on the hook; it would defeat callback assumptions. Use the external deployer.

## 6. Mandate terms and lifecycle

### 6.1 Immutable terms

| Field | Type / constraint | Meaning |
| --- | --- | --- |
| `buyer` | Nonzero address | Funds and receives refund |
| `manager` | Nonzero address | Capital owner and activation authority |
| `managerRecipient` | Nonzero address | Receives earned service payment after fee |
| `platformRecipient` | Nonzero address | Receives service fee |
| `paymentToken` | Approved ordinary ERC-20 | P0 mock USDC locally; separate from vault custody even if it is a pool asset |
| `budget` | `uint128`, positive | Total amount reserved for service and platform fee |
| `durationSeconds` | `uint64`, 60 to 2,592,000 | Fixed original duration; 3,600 in demo |
| `activationDeadline` | `uint64`, future | Last moment manager may activate |
| `target0NetInput` | `uint128`, positive | Required token0-in curve capacity |
| `target1NetInput` | `uint128`, positive | Required token1-in curve capacity |
| `maxPriceMoveBps` | `uint16`, 1 to 1,000 | Symmetric bounds in canonical token1/token0 price |
| `platformFeeBps` | `uint16`, 0 to 1,000 | Default 500; immutable |
| `metricVersion` | Constant identifier | `POOL_RELATIVE_NET_INPUT_V1` |
| `poolId` | Exact expected PoolId | No switching pools |

Use a single hash of the complete encoded terms across contracts and frontend. Do not pack heterogeneous values with ambiguous encodings. Native ETH, rebasing assets, transfer-tax assets, callbacks on transfer, and unrestricted third-party assets are outside the deployment allowlist.

### 6.2 Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Unfunded
    Unfunded --> Funded: Buyer funds
    Unfunded --> Cancelled: Buyer cancels
    Funded --> Active: Manager activates
    Funded --> Cancelled: Buyer cancels or deadline expires
    Active --> Settled: End reached and finalize called
    Active --> Terminated: Manager stops early
    Cancelled --> [*]
    Settled --> [*]
    Terminated --> [*]
```

The passage of time does not itself execute a transaction. Before finalization, an active mandate may already be past its end timestamp; views must report this explicitly.

- `fund()`: buyer only; state Unfunded; before deadline; transfer exactly `budget`; verify balance delta; state Funded. Funding is one-time, not incremental.
- `activate()`: manager only; Funded; `block.timestamp <= activationDeadline`; require the registered positions currently qualify; set `startTime = now`, `endTime = now + originalDuration`; start the hook clock atomically. Initial capital may be deployed before funding/activation.
- Pre-activation cancellation: buyer can cancel Unfunded or Funded; anyone can expire a non-active mandate when `now > activationDeadline`. A funded cancellation creates a full buyer refund entitlement. Manager can withdraw its capital independently.
- Normal finalization: anyone can call at or after `endTime`; seal the clock at `endTime`, create fixed entitlements, and mark Settled. Do not require the keeper, manager, or buyer to be online.
- Early termination: manager only, while active before the end; seal at current time and mark Terminated. Future time earns nothing. The denominator remains the **original duration**.
- Terminal actions are idempotent for finalization views and cannot create additional entitlements. Claims may follow at any time.

The buyer cannot cancel after activation. The manager may exit early but cannot receive payment for undelivered future time. This is a prepaid, prorated service arrangement, not a guarantee backed by a bond.

## 7. Hook permissions and callback behavior

### 7.1 Required flags

| Permission | Enabled | Purpose |
| --- | --- | --- |
| `beforeInitialize` | Yes | Restrict the pool, caller, and initial price |
| `afterInitialize` | No | No separate post-initialization work |
| `beforeAddLiquidity` | Yes | Authenticate vault, checkpoint old state, validate bounded registry |
| `afterAddLiquidity` | Yes | Read actual position liquidity, refresh capacity |
| `beforeRemoveLiquidity` | Yes | Authenticate vault and checkpoint old state |
| `afterRemoveLiquidity` | Yes | Refresh position liquidity and capacity |
| `beforeSwap` | Yes | Checkpoint service time before price changes |
| `afterSwap` | Yes | Recompute capacity at the resulting price |
| `beforeDonate`, `afterDonate` | No | Donations do not change price, ranges, or liquidity units |
| All four return-delta permissions | No | No custom swap accounting or skim |

For the pinned core constants, the mask is `0x2fc0`: bits 13, 11, 10, 9, 8, 7, and 6. Compute the mask from named constants in code and assert it matches the deployed address. This adds an initialization guard to the earlier six-callback sketch. [S6]

### 7.2 Callback rules

Use OpenZeppelin BaseHook entrypoints and override their internal implementations. Every callback must be restricted to the configured PoolManager and the exact PoolId. The `sender` argument for a liquidity modification must equal the bound vault, irrespective of what `hookData` claims. [S9]

Return the required selector. `beforeSwap` returns zero custom delta and no fee override; `afterSwap` returns zero custom delta. After-liquidity callbacks return zero BalanceDelta. The static pool fee is configured at deployment, with 3,000 fee units as the demo default (0.30%).

For a zero liquidity delta, the inspected core dispatches the remove-liquidity callbacks. Fee collection therefore must not be treated as a real withdrawal or accidentally delete a live registry entry. [S6]

### 7.3 Hook work by stage

Before a price or liquidity mutation:

1. Authenticate the callback and PoolId.
2. For a liquidity mutation, authenticate the vault and validate the range/salt operation.
3. Accrue the **previous** stored qualification state through the bounded current timestamp.

After the mutation:

1. Update the changed position's cached liquidity from the authoritative core state, if applicable.
2. Read the new pool sqrt price.
3. Recompute both directional capacities from the bounded registered positions.
4. Store the new qualification state for future elapsed time.
5. Emit a qualification-transition event only if its boolean changes. Regular event volume should remain bounded.

Callbacks never revert just because the service target is missed. Unauthorized actions, malformed state, and core safety constraints may still revert. After the service clock is sealed, skip depth recomputation while retaining pool authentication and registry maintenance so capital can be unwound.

### 7.4 Range registry

The hook maintains at most three nonzero positions. A position is identified by `(vault, tickLower, tickUpper, salt)`. Use a deterministic salt derived from the range; only one live position per unique range is allowed in P0.

- Tick bounds must be ordered, valid, and multiples of tick spacing.
- Overlapping ranges are allowed and their liquidity adds where they overlap.
- Validate available registry capacity before accepting a new range.
- Read the changed position after core applies the modification. Never trust calldata as evidence of its resulting liquidity.
- A zero-balance position releases its registry slot; its historical event data remains available offchain.
- At most three positions may exist even during a rebalance. Remove old positions before adding replacements.
- Never count unregistered positions, wallet balances, uncollected fee balances, or another pool's liquidity as depth.

## 8. Depth measurement specification

### 8.1 Exact metric

Let `P` be the canonical pool price: raw units of token1 per raw unit of token0. Let `s = sqrt(P)`. In Solidity, the pool stores `S = floor(s * 2^96)`.

The two metrics are:

- `capacity0`: conservative token0 **net curve input** supported as the canonical price decreases toward `P * (1 - bps / 10000)`.
- `capacity1`: conservative token1 **net curve input** supported as the canonical price increases toward `P * (1 + bps / 10000)`.

“Net curve input” is the part applied to the AMM curve, excluding all swap fees. “Terminal movement” compares ending pool spot price with starting pool spot price. It is not average execution slippage. When the displayed pair is inverted, transform the bounds correctly; reciprocal percentages are not symmetric.

The mandate qualifies if and only if:

```text
capacity0 >= target0NetInput AND capacity1 >= target1NetInput
```

### 8.2 Price-bound rounding

Compute sqrt-ratio multipliers once from the immutable basis-point bound. Do not apply a 1% price limit as a 1% sqrt-price limit.

Conceptual exact expressions:

```text
lowerSqrtMultiplier = sqrt((10000 - bps) / 10000)
upperSqrtMultiplier = sqrt((10000 + bps) / 10000)
```

Use integer Q96 multipliers. Round the lower multiplier and lower resulting price **up**, and the upper multiplier and upper resulting price **down**. These choices tighten the accepted band. A concrete construction uses Q192-scaled rational values, rounding division up for the lower value, then a ceiling integer square root; the upper construction uses floor division and floor square root. Use checked casts and full-precision multiplication/division.

Clamp only to valid core sqrt-price limits, tightening the band further. Keep the intermediate bound in a wide integer until it is clamped, then checked-cast to `uint160`; casting an out-of-range upper bound before clamping would revert unnecessarily. If a direction has no representable positive-width band, its capacity is zero. Test extrema and one-unit rounding boundaries. Never square a 160-bit sqrt price in ordinary 256-bit arithmetic without overflow-safe handling.

### 8.3 Piecewise liquidity and gaps

Each range has sqrt boundaries `[a_i, b_i]` and liquidity `L_i`. Build the sorted unique set of at most six range boundaries plus the current price and the chosen side's endpoint. Walk outward from the current price.

For each positive-width segment:

1. Determine the sum of liquidity in ranges covering the segment interior.
2. If this sum is zero, **stop the walk**. Do not count liquidity beyond an empty gap.
3. Compute the segment's net input and add it with conservative downward rounding.
4. Stop at the price bound.

This is deliberately a **contiguous-depth** measure. Core can traverse empty tick space; P0 does not credit liquidity behind the first gap. The conservative restriction is part of `metricVersion` and must appear in the metric tests and UI help.

At an exact range endpoint, use the range coverage of the segment on the direction being traversed. Do not blindly reuse the pool's current active-liquidity number for both directions. A range ending at the current price may contribute in the decreasing-price direction; a range starting there may contribute in the increasing direction.

Use cached range liquidity refreshed after every authorized modification, and validate that cache against StateLibrary in integration tests. Swaps change price and inventory composition but do not change each position's liquidity units. [S7]

### 8.4 Segment formulas

For square-root prices `a < b` and constant segment liquidity `L`:

```text
token0 amount = L * (1/a - 1/b)
token1 amount = L * (b - a)
```

Use the pinned `SqrtPriceMath.getAmount0Delta` and `getAmount1Delta` with Q96 inputs and conservative rounding; do not reimplement their overflow-sensitive internals. [S12]

The segment sum may understate theoretical capacity by a few raw units due to repeated rounding. This is acceptable. Overstatement is not. Do not add a generous tolerance to the onchain eligibility comparison.

The implementation must bound intermediate liquidity sums consistently with core's valid pool state. A cast overflow must not silently wrap. Reject unsupported inputs during deployment/liquidity validation rather than trying to recover from impossible arithmetic inside a swap.

### 8.5 Independent example

For a theoretical constant-liquidity segment covering the complete band:

| Variable | Value |
| --- | --- |
| token0 | WETH, 18 decimals |
| token1 | USDC, 6 decimals |
| Human price | 3,000 USDC/WETH |
| Raw-unit price | `3e-9` token1/token0 |
| Liquidity | `4e16` |
| Price bound | 100 bps |
| Theoretical decreasing-side capacity | Approximately **3.679100077352252462 WETH** |
| Theoretical increasing-side capacity | Approximately **10,927.201102 USDC** |

These values were calculated with an independent high-precision decimal calculation for this specification. Solidity fixtures must derive the Q96 price, use actual tick-aligned positions, and account for their conservative rounding; do not assert exact equality to the unrounded real-number model.

This example meets the 3 WETH / 10,000 USDC requirements. It is not a USD valuation oracle and it does not assume that WETH sorts before USDC in every deployment.

### 8.6 Validation approach

Implement a separate high-precision reference model outside Solidity. Generate fixed vectors and seeded randomized cases for overlaps, adjacent ranges, gaps, both token orderings, and prices at boundaries. Compare against actual fee-free core swaps up to the same conservative stopping price; add nonzero-fee tests that explicitly distinguish gross token input from the net curve metric.

Do not use a Quoter in a callback. A quote is an execution simulation with different context and cost, not a safe state-reading primitive for the hook hot path.

## 9. Service-time accounting

### 9.1 State

```text
started: bool
sealed: bool
startTime: uint64
endTime: uint64
lastCheckpoint: uint64
qualifiedSeconds: uint64
currentlyQualified: bool
capacity0: uint256
capacity1: uint256
```

Use one authoritative clock in the hook. Escrow reads or seals this clock; it does not maintain a competing counter. Activation records the timestamps returned by that clock, if timestamps are mirrored for convenience, rather than deriving a second independent schedule.

### 9.2 Accounting rule

The stored qualification applies to the interval beginning at the previous checkpoint. Before changing the relevant pool state:

```text
if not started or sealed:
    return

t = min(block.timestamp, endTime)
if t > lastCheckpoint:
    if currentlyQualified:
        qualifiedSeconds += t - lastCheckpoint
    lastCheckpoint = t
```

After the mutation, compute and store the state that applies to the next interval. Initialization sets `lastCheckpoint = startTime` and reads the established positions. No pre-start time earns payment. Once sealed, no later action changes the final counter.

Accrue integer seconds, then perform monetary multiplication once at settlement. Do not round a payment on every swap.

### 9.3 Timestamp semantics and manipulation boundaries

- Multiple actions at the same timestamp add no extra time.
- A same-block add/remove sequence that ends without service does not earn duration merely because it briefly qualified.
- If the final state at a timestamp is qualifying and persists until the next timestamp, that subsequent interval is credited.
- A rebalance that temporarily removes liquidity and restores it atomically consumes no measured seconds; intermediate states are still processed correctly.
- This is a timestamped, piecewise-state convention. It does **not** prove that every intra-block state met the target or that every attempted trade was fillable.
- Chain timestamps and sequencer behavior affect the clock. Do not advertise it as wall-clock infrastructure uptime.
- With no pool activity, pool-relative depth remains unchanged. A later checkpoint/finalization may accrue the elapsed interval; an external price feed cannot be assumed unchanged in the same way.

### 9.4 Public checkpoint and projected views

`checkpoint()` is permissionless when PoolManager is locked and the vault is not in an operation. It only advances the clock using stored qualification; it cannot rewrite terms or invent range liquidity. It may optionally emit the current accrued total.

`previewQualifiedSeconds()` includes the uncheckpointed interval mathematically, bounded by the service end. The frontend labels this as a view projection, not an independently settled payment.

Prevent public activation, checkpoint, finalization, and termination from executing while PoolManager is unlocked. A malicious contract must not seal a mandate against an intermediate flash-accounting state. Use the pinned TransientStateLibrary lock-state read, together with the vault's operation guard. [S13]

### 9.5 Required accounting vector

| Interval | Qualification | Credited seconds |
| --- | --- | --- |
| 1,000 to 1,600 | True | 600 |
| 1,600 to 2,200 | False | 0 |
| 2,200 to 4,600 | True | 2,400 |

Original duration is 3,600 seconds and final credited duration is 3,000. Calling finalization long after timestamp 4,600 must still return 3,000. Early termination at 2,800 instead credits 1,200, still divided by the original 3,600-second term.

## 10. Escrow, payment, and refunds

Let `B` be the exact funded budget, `Q` final qualifying seconds, `D` original duration, and `F` fee basis points.

```text
grossEarned = floor(B * Q / D)
platformFee = floor(grossEarned * F / 10000)
managerPayment = grossEarned - platformFee
buyerRefund = B - grossEarned
```

Use full-precision multiplication/division. By construction:

```text
managerPayment + platformFee + buyerRefund == B
0 <= Q <= D
0 <= grossEarned <= B
```

For the section 9 vector with a 12,000 USDC budget and a 5% platform fee:

- Gross earned: 10,000 USDC.
- Manager: 9,500 USDC.
- Platform: 500 USDC.
- Buyer refund: 2,000 USDC.

For early termination at 2,800: gross earned is 4,000; manager receives 3,800; platform receives 200; buyer receives 8,000.

### 10.1 Settlement and claims

Finalization creates entitlements but makes no outgoing token transfers. Credit a `claimable[address]` mapping, adding rather than overwriting when recipients coincide. Track finalized and claimed totals separately. Claim functions transfer only to the recorded beneficiary; anyone may trigger a beneficiary's claim without redirecting it.

Use checks-effects-interactions, SafeERC20, and a reentrancy guard. A token transfer failure reverts only that claim. Repeated settlement cannot add another entitlement. Repeated claim cannot pay twice. Funding and payout functions must not rely on service-event logs supplied by users.

If unsolicited payment tokens arrive, they do not enlarge `B` or payouts. A narrowly scoped excess recovery can run only after terminal settlement and may transfer `balance - outstandingLiabilities` to the fixed buyer. It must never touch an entitlement. Pool assets in the vault are a separate custody domain.

### 10.2 Early exit and recovery

The manager may terminate service without first removing liquidity. Sealing the clock must use the cached state and bounded arithmetic, not a fresh complicated depth calculation. Once sealed, the manager can unwind positions and withdraw capital.

This sequencing ensures that a recipient's failure or an inability to complete one unwind does not block calculation of the buyer's refund. It does not guarantee recovery from every possible contract bug; avoiding custom administrative fund seizure is intentional.

## 11. Vault and active management

### 11.1 Custody and permissions

The vault owns core positions directly as `msg.sender` to PoolManager. It holds idle token0/token1 inventory and collected trading fees. No NFT or public share token is needed for P0.

- Manager may deposit supported pool assets before and during the mandate.
- Manager may withdraw freely before activation, subject to unwinding positions.
- During active service, principal and trading-fee withdrawals are locked. Rebalances and deposits remain available.
- At expiry, anyone may finalize; the manager may then withdraw.
- Early withdrawal requires terminal service state first.
- The operator can execute only the bounded management action. It cannot withdraw, change economic terms, invoke arbitrary targets, change recipients, or activate/terminate a mandate.
- Manager can replace or disable the operator. Disabling it does not stop the service clock.

### 11.2 P0 strategy: recenter with existing inventory

Use a simple, explainable strategy: maintain one main centered range, with optional supporting ranges, and retain both assets as idle inventory for repair. On a shortfall or an approaching range edge, compute a candidate recentering plan from current state.

P0 rebalances **remove and add liquidity only**. They do not perform an inventory swap. This keeps the build bounded and avoids introducing arbitrary router permissions and a second execution-risk problem. The keeper must estimate whether the resulting asset balances can fund the new ranges.

If inventory is insufficient, the attempt must fail safely and expose `NeedsInventory`; the manager can top up or accept a period of nonpayment. Do not fabricate a successful rebalance or promise that every market move can be repaired.

### 11.3 Plan validation

Define a typed `RebalancePlan` with:

- Monotonic expected operation nonce.
- Short transaction deadline.
- Expected current tick and maximum allowed drift.
- At most three target ranges with desired absolute liquidity values.
- Per-token maximum net wallet contribution and minimum final idle balances.
- A requirement that resulting positions qualify when the action is a service repair.

The manager or current operator may submit it. Validate tick spacing, range width bounds, maximum center shift, maximum position count, per-position liquidity bounds, cooldown, nonce, and current service state. Limits are fixed policy at deployment. Never permit `delegatecall`, arbitrary call targets, or free-form router calldata.

Use proper mathematical floor division for negative tick alignment; Solidity's signed division truncates toward zero. Test centers on both sides of tick zero and near global limits.

Suggested local-demo policy defaults, to be adjusted only with recorded test evidence:

| Parameter | Initial value |
| --- | --- |
| Maximum positions | 3 |
| Tick spacing | 60 |
| Minimum range width | 240 ticks |
| Maximum range width | 12,000 ticks |
| Maximum center shift per operation | 600 ticks |
| Rebalance cooldown | 60 seconds |
| Plan lifetime | At most 60 seconds |
| Expected-tick drift tolerance | 60 ticks |

These are product limits, not Uniswap defaults or claims of optimal strategy performance.

### 11.4 Unlock flow

1. Validate caller, plan, time, and operation state while PoolManager is locked.
2. Set a vault operation guard and bind the pending operation hash.
3. Call `PoolManager.unlock(encodedPlan)`.
4. Inside `unlockCallback`, require the exact PoolManager caller and the expected pending operation hash.
5. Remove old liquidity needed for replacement, freeing registry slots.
6. Add the target positions using the available inventory and resulting internal credits.
7. Resolve the vault's net token0 and token1 deltas: a negative delta is owed by the vault; a positive delta is owed to the vault.
8. For ERC-20 payment, use the required sync/transfer/settle sequence or the pinned CurrencySettler helper correctly; take positive balances only to this vault. Do not settle the same fee twice. [S8, S14]
9. Require both currency deltas to be zero before returning.
10. Once unlock returns and PoolManager is locked, clear the operation guard, verify final idle-balance bounds and the desired qualification outcome, update nonce/cooldown, and emit results.

All steps are atomic. Any failed condition rolls back positions, transfers, nonce, clock changes, and registry updates.

`callerDelta` already includes the accrued fees reported by core. The second `feesAccrued` return is descriptive; adding it again would double-count. Use it for reporting only. [S8]

Do not apply a blanket reentrancy guard that rejects the expected PoolManager callback. Guard public vault actions and authenticate the nested callback with the operation state instead. No callback may initiate another vault management operation.

## 12. Interfaces, events, and errors

The following names define the intended application API. They are **proposed Pillar interfaces**, not copied Uniswap signatures. Generate exact Solidity interfaces and TypeScript ABIs during implementation.

### 12.1 Contract methods

| Contract | Method | Caller / behavior |
| --- | --- | --- |
| Hook | `bind(vault, escrow)` | Bootstrapper once |
| Hook | `start()` | Escrow only; initializes clock from configured duration |
| Hook | `seal()` | Escrow only; clamps to `min(now, endTime)` and freezes measurement |
| Hook | `checkpoint()` | Anyone, only outside an unlock/management operation |
| Hook | `getDepth()` | Current capacities and qualification; expose metric version |
| Hook | `getClock()` | Stored clock plus projected qualifying duration |
| Hook | `getPositions()` | At most three range/salt/liquidity entries |
| Escrow | `fund()` | Buyer, exact one-time budget |
| Escrow | `activate()` | Manager, funded and qualifying |
| Escrow | `cancelBeforeActivation()` | Buyer; no active service |
| Escrow | `expireUnactivated()` | Anyone after deadline |
| Escrow | `finalize()` | Anyone at or after end; safe on already terminal states |
| Escrow | `terminateEarly()` | Manager; seals service before funds can leave vault |
| Escrow | `claimFor(beneficiary)` | Anyone; payout destination is fixed beneficiary |
| Escrow | `previewSettlement()` | Explicitly provisional until terminal |
| Vault | `deposit(amount0, amount1)` | Manager; exact received amounts |
| Vault | `rebalance(plan)` | Manager/operator; typed policy checks and authenticated unlock |
| Vault | `collectFees()` | Manager/operator; returns fees into vault, never to operator |
| Vault | `unwind()` | Manager; only pre-activation or terminal |
| Vault | `withdraw(amount0, amount1)` | Manager, permitted lifecycle state, fixed capital-owner destination |
| Vault | `setOperator(operator)` | Manager; zero address disables automation |
| Vault | `canRebalance()` | Reason codes and policy state, no promise that execution cannot race |
| Vault | `unlockCallback(data)` | Exact PoolManager plus pending-operation authentication |

Avoid public getters that misleadingly return a cached current depth after a mandate has been sealed. Return `measurementActive = false` with the last measured values, or provide a separately named bounded `previewCurrentDepth()` view that recomputes without changing final service data.

### 12.2 Events

| Event | Minimum useful fields |
| --- | --- |
| `StackDeployed` | chain context, PoolId, hook, vault, escrow, terms hash, policy hash |
| `Funded` | buyer, payment token, budget |
| `Activated` | start time, end time, metric version |
| `ServiceStateChanged` | effective timestamp, qualification, both capacities, accumulated qualifying seconds |
| `Checkpointed` | bounded timestamp and accumulated qualifying seconds |
| `PositionTracked` | range, salt, resulting liquidity |
| `Rebalanced` | nonce, executor, old/new center, post-state qualification, idle amounts |
| `RebalanceSkipped` | Backend log only unless an explicit onchain action needs a receipt |
| `OperatorChanged` | previous and new operator |
| `Finalized` | terminal reason, final seconds, gross earned, fee, manager payment, buyer refund |
| `Claimed` | beneficiary and amount |

Use indexed fields deliberately: PoolId where needed, relevant addresses, and operation nonce. Do not log secrets. Contract logs contain raw integer amounts; the UI formats them using verified decimals.

### 12.3 Error families

Define custom errors covering unauthorized caller, invalid PoolId, unbound contracts, invalid lifecycle state, deadline exceeded, not yet expired, invalid range, too many ranges, wrong salt, invalid nonce, cooldown active, price drift, insufficient inventory, unmet postcondition, short funding, unsupported token, nonzero currency delta, nested operation, PoolManager unlocked, and duplicate activation.

The backend and UI must map these into useful action messages. A failed repair should say that inventory or a policy bound prevented it, rather than reporting “something went wrong.”

## 13. Keeper and backend

### 13.1 Responsibilities

Use a small TypeScript service in `backend/`, with Viem for chain access. Fastify is sufficient for the read API. Keep the keeper, chain reader, indexer, strategy planner, and HTTP handlers as separate modules. No hosted database or queue is required for the local demo; SQLite is enough for replayable event storage.

The backend may be offline without invalidating service accounting. This failure can still prevent rebalancing and cause nonpayment; show that operational consequence honestly.

### 13.2 Keeper cycle

1. Read chain ID, escrow state, deadline, latest pool state, ranges, nonce, cooldown, and wallet inventory at a consistent block.
2. Exit if terminal, expired, operator-disabled, cooldown-bound, or healthy without a repair trigger.
3. Construct a bounded target-range plan. The planner may use a single main range initially.
4. Estimate removable inventory and target liquidity with integer math. Reserve explicit rounding headroom.
5. Simulate the actual `rebalance` call with the configured operator as sender.
6. Broadcast only after successful simulation, a configured gas-price ceiling check, and duplicate-operation prevention.
7. Await receipt and reconcile its nonce, events, and final contract state.
8. On stale nonce, price drift, or reverted simulation, reread state and back off. Do not blindly retry the same plan.

Keep only one in-flight operation per vault. Persist the pending transaction hash and expected nonce. On restart, resolve its receipt or replacement before sending another transaction. A simulation is a preflight, not a guarantee that state will remain unchanged. [S17]

The operator key must have no withdrawal role and must never be embedded in frontend assets. Gas is funded separately from the service escrow. The P0 fee model does not secretly reimburse automation from buyer funds.

### 13.3 Event indexing and reorgs

- Start at the recorded deployment block.
- Identify logs by chain ID, transaction hash, and log index; retain block hash and number.
- Treat new logs as provisional until a configurable confirmation policy is met.
- Detect a changed canonical block hash, roll back derived rows from that point, and replay.
- Backfill missing logs after a reconnect. WebSocket subscriptions alone are insufficient.
- Use contract reads for final entitlements and claims. An indexer bug must never determine a payout.
- Surface last indexed block and lag. Do not display stale history as current state.

### 13.4 Read API

| Route | Response |
| --- | --- |
| `GET /health` | Process, RPC, indexer lag, keeper status |
| `GET /mandates` | Configured stacks and lifecycle summaries |
| `GET /mandates/:escrow` | Immutable terms, addresses, code version, current status |
| `GET /mandates/:escrow/depth` | Raw capacities, targets, metric version, source block |
| `GET /mandates/:escrow/timeline` | Qualification intervals and management events |
| `GET /mandates/:escrow/settlement` | Contract-derived provisional or final entitlements |

All amounts, large integers, and timestamps must have unambiguous encodings. Serialize token amounts as decimal strings. Return chain ID, block number, and whether data is provisional. Validate addresses and allow only configured networks and contracts.

No unauthenticated HTTP endpoint may submit a privileged transaction or change keeper policy. For the demo, process configuration and the manager's wallet are enough; do not build an unnecessary user-account system.

## 14. Frontend requirements

Use Next.js App Router, TypeScript, and Viem/Wagmi. Pin compatible package versions and use the generated contract ABIs. A basic injected-wallet connector is sufficient; wallet-brand integration is not a judging goal. Follow current framework installation requirements rather than relying on a stale template. [S18]

### 14.1 Screens

**Mandate overview:** network, asset pair, lifecycle, buyer, manager, start/end, funding, current fulfillment, and a clear metric explanation.

**Terms and funding:** immutable targets, units, price bounds, duration, maximum spend, fee split, activation deadline, recipients, and pool identity. Funding approval and funding transaction must be separate visible wallet actions where required. Show all terms before signing.

**Service dashboard:** directional capacity versus target, qualification status, qualifying seconds, service timeline, gross accrued estimate, manager estimate, platform estimate, and projected refund. Label estimates; do not call them paid funds.

**Management panel:** actual positions, idle balances, operator status, last rebalance, cooldown, and repair reason. Manager can deposit, replace the operator, activate, terminate, and withdraw when allowed. Display any inventory deficit in token units.

**Settlement:** final credited duration and three amounts, claim status, and transaction links. After finalization, final values must not continue ticking upward in the browser.

### 14.2 UX rules

- Show both token symbols and verified addresses; symbols alone are not identity.
- Format both 6-decimal and 18-decimal tokens correctly. Never convert money through JavaScript floating-point arithmetic.
- Display the pool-price orientation and correctly convert bounds if the user changes display orientation.
- Show a “Local demo / mock assets” banner for mock deployments.
- A disconnected wallet can inspect the mandate. Connecting enables only actions authorized to that address.
- Show chain mismatch, insufficient balance, missing approval, wallet rejection, pending, replaced, failed, and confirmed transaction states.
- Refresh from chain after receipts. A successful HTTP response is not proof of transaction confirmation.
- Degraded API service must leave essential direct contract reads available.
- Keep keyboard operation, labels, error contrast, and mobile layouts usable.

Avoid an APR headline. The product sells a service, and the manager bears capital risk that the service revenue figure does not capture.

## 15. Repository, dependencies, and local setup

### 15.1 Repository layout

Use these top-level directories, with generated artifacts clearly separated from hand-written code:

```text
contracts/
  src/PillarHook.sol
  src/PillarVault.sol
  src/ServiceEscrow.sol
  src/PillarDeployer.sol
  src/libraries/DepthMath.sol
  src/libraries/ServiceAccounting.sol
  src/interfaces/
  test/unit/
  test/integration/
  test/invariant/
  test/fixtures/
  test/mocks/
  script/DeployLocal.s.sol
  script/DeploySepolia.s.sol
  foundry.toml
  remappings.txt
  dependencies.lock.json
frontend/
  src/app/
  src/components/
  src/lib/contracts/
backend/
  src/chain/
  src/indexer/
  src/keeper/
  src/strategy/
  src/http/
packages/
  abi/
  shared/
scripts/
  bootstrap-deps.sh
  export-abis.ts
  depth-reference.py
  demo.ts
  verify-deployment.ts
deployments/
  31337.json
docs/
  IMPLEMENTATION_STATUS.md
  DEPENDENCIES.md
  SECURITY.md
  TEST_RESULTS.md
  GAS_REPORT.md
  INTEGRATIONS.md
  DEMO.md
README.md
PILLAR_README_PRD_TRD.md
.env.example
pnpm-workspace.yaml
pnpm-lock.yaml
```

This is a proposed layout, not a claim that these files already exist. The repository README should become a concise running guide once implementation is complete; preserve this file as the detailed design.

### 15.2 Coherent Solidity baseline

The following commits were resolved from official repository metadata and the OpenZeppelin `v1.1.1` dependency tree. Use them as the starting closure, not a mix of independently selected latest branches. [S9, S15]

| Dependency | Pinned revision |
| --- | --- |
| OpenZeppelin/uniswap-hooks | `bd5287c4a9f5c22c2393f7587a9b357662916115` — tag `v1.1.1` |
| Uniswap/v4-core | `d153b048868a60c2403a3ef5b2301bb247884d46` |
| Uniswap/v4-periphery | `7ebd04b161745b75ed0c24ba2df3bc7c25f65606` |
| OpenZeppelin/openzeppelin-contracts | `fcbae5394ae8ad52d8e580a3477db99814b9d565` |
| foundry-rs/forge-std | `a6d71da563bbb8d6eef8fbec3a16c61c603d2764` |

For comparison, core's original `v4.0.0` tag resolved to `e50237c43811bd9b526eff40f26772152a42daba`. Do **not** substitute that commit into this dependency set without resolving the type/import differences and rerunning the compatibility gate.

Use Solidity **0.8.26** and the **Cancun** EVM target for the core build. The inspected PoolManager pins that compiler version. Foundry **v1.8.6** was the latest stable release reported by the official API during research; record the installed build and verify compatibility rather than assuming a tool version proves correctness. [S8, S16]

The baseline is not an assertion that every dependency is the newest available release or that the combined Pillar implementation has already compiled. Milestone 0 must prove the selected combination. If an upstream security fix requires a different closure, record the evidence and exact replacement commits before proceeding.

### 15.3 Dependency installation policy

Prefer reproducible vendored dependency directories without introducing git submodules. Implement `bootstrap-deps.sh` using exact repository/commit inputs, preserving licenses and recording hashes. Do not download and execute arbitrary installation scripts from undocumented hosts.

Explicit remappings must resolve both `@uniswap/v4-core/` and any `v4-core/` imports to the **same** directory. Likewise resolve periphery, OpenZeppelin contracts, hooks, and forge-std consistently. Do not let auto-remapping select a nested second copy of core.

Import only needed libraries. P0 does not need an entire alternative AMM or an ERC-4626 implementation because a hook package happens to include one.

Recommended Foundry settings:

```toml
[profile.default]
src = "src"
test = "test"
script = "script"
out = "out"
libs = ["lib"]
solc_version = "0.8.26"
evm_version = "cancun"
optimizer = true
optimizer_runs = 200
ffi = false

[profile.default.fuzz]
runs = 512

[profile.default.invariant]
runs = 128
depth = 64
fail_on_revert = true
```

Use bounded handlers for the invariant suite so unexpected reverts are visible. Put expected-revert attack cases in explicit tests. Higher run counts are a later targeted confidence step, not a substitute for useful properties. [S19]

Use Node.js 24.x as the project runtime baseline if supported by the resolved packages; pin the patch in the runtime configuration. Pin pnpm and frontend/backend dependencies during scaffolding, commit the lockfile, and use frozen-lockfile installs in CI. Avoid claiming unchecked npm versions in this document.

### 15.4 Local commands to implement

The following are the required command interface after scaffolding, **not runnable scripts delivered by this specification**:

```bash
pnpm install --frozen-lockfile
pnpm deps:bootstrap
pnpm contracts:build
pnpm contracts:test
pnpm abi:export
pnpm dev:chain
pnpm deploy:local
pnpm dev:backend
pnpm dev:frontend
pnpm demo
pnpm test:e2e
```

Document which commands run persistently in separate terminals. The local demo uses only Anvil accounts and mock assets. It must reject an unexpected chain ID before using local test credentials.

The test runner should also expose `forge fmt --check`, `forge build`, `forge test`, a named invariant suite, and gas snapshots from `contracts/`. Record the commands actually executed, including failures and fixes.

## 16. Tests and acceptance gates

### 16.1 Required tests

| ID | Test | Required result |
| --- | --- | --- |
| T-01 | Dependency/ABI smoke test | Real PoolManager and hook compile; PoolOperation types and callback selectors agree |
| T-02 | Hook address permissions | Correct CREATE2 address passes; wrong flags fail validation |
| T-03 | Initialization hijack | Wrong caller, key, or initial price cannot initialize the protected pool |
| T-04 | Callback authorization | Direct calls from outsiders fail; wrong PoolId fails |
| T-05 | Position authority | Any PoolManager caller other than the vault cannot add/remove liquidity |
| T-06 | Registry integrity | Three-position bound, salts, zero-liquidity collection, slot reuse, and authoritative cache consistency |
| T-07 | Constant-liquidity math | Independent decimal vectors agree within documented conservative rounding |
| T-08 | Piecewise math | Overlap, adjacent ranges, gaps, one-sided coverage, and exact endpoints work in both directions |
| T-09 | Numerical extremes | Minimum/maximum price, high liquidity, decimal differences, tiny amounts, and bounds do not wrap |
| T-10 | Core comparison | Real swaps to the chosen stopping price validate the capacity measure; fee handling is explicit |
| T-11 | Clock transitions | The full section 9 vector produces exactly 3,000 qualifying seconds |
| T-12 | No-activity interval | Later checkpoint/finalize accrues unchanged state correctly |
| T-13 | Same timestamp | Repeated actions and a transient add/remove create no extra credited time |
| T-14 | Start/end boundaries | No pre-start accrual, no post-end accrual, one activation only |
| T-15 | Early termination | Original-duration denominator; section 10 early-exit amounts match |
| T-16 | Settlement conservation | Manager plus platform plus refund equals budget exactly |
| T-17 | Funding behavior | Short transfers fail; unsupported token semantics are not silently accepted |
| T-18 | Claims | Reentrancy, repeated claim, repeated finalization, and coincident recipients cannot overpay |
| T-19 | Partial payout failure | One beneficiary's failed transfer does not block other claims |
| T-20 | Locked/unlocked lifecycle | An external contract inside an unlock cannot activate, checkpoint, finalize, or terminate against intermediate state |
| T-21 | Vault delta settlement | Both currency deltas are zero after every operation; accrued fees are not counted twice |
| T-22 | Successful active repair | Real remove/add operation restores service; nonce and cooldown update once |
| T-23 | Failed repair | Insufficient inventory, slippage bounds, or postcondition failure reverts all state changes |
| T-24 | Operator compromise bounds | Operator cannot withdraw, replace itself, redirect funds, or call arbitrary targets |
| T-25 | Principal exit | Manager can terminate, seal, unwind, and withdraw without waiting for recipient claims |
| T-26 | Public swaps | Exact-input and exact-output swaps work while service is below target, subject to ordinary core constraints |
| T-27 | Self-call regression | Test demonstrates why hook-initiated modifications are skipped; actual vault path always records callbacks |
| T-28 | Indexer restart/reorg | Replay yields the same canonical timeline; duplicate logs do not duplicate events |
| T-29 | Keeper race/restart | Stale plans and pending transactions do not cause blind resubmission or duplicate execution |
| T-30 | UI reconciliation | Displayed terms, units, estimates, and terminal claims match onchain values |
| T-31 | Sealed-state recovery | Finalized metric cannot change; unwinding no longer invokes unnecessary depth math |
| T-32 | Token order reversal | Same economic fixture works with reversed sorted addresses and correct displayed orientation |

### 16.2 Invariants

Use handlers that exercise swaps, valid rebalances, deposits, checkpoints, time advances, finalization, and claims across the actual deployed stack. Assert:

1. `qualifiedSeconds` is monotonic and bounded by the original duration.
2. `lastCheckpoint` never moves backward or past the service end once started.
3. Terminal clock data and payout entitlements never change.
4. Claimed amounts plus outstanding liabilities never exceed the originally funded budget.
5. Registry contents match core positions, including overlaps and zero-liquidity transitions.
6. No unauthorized address becomes a position owner in the protected pool.
7. At most three live positions exist.
8. Every successful vault operation leaves its PoolManager currency deltas at zero.
9. Failed operations leave balances, clock, registry, nonce, and entitlements unchanged.
10. An operator can only move capital between the vault and its approved pool positions.

Track handler call counts. A campaign that passes because every meaningful action reverted is not acceptable evidence.

### 16.3 Gas and boundedness

Measure one-range and three-range cases, with and without a qualification transition, against the same pool operations using a minimal comparable hook. Report absolute gas and incremental gas separately.

Record swap, add/remove, checkpoint, activation, repair, finalize, and claim costs. Check deployed runtime bytecode sizes as well. Do not invent a gas estimate or claim gas savings before measuring.

Before the UI phase, agree on a numeric incremental-swap-gas budget using these measurements and the chosen chain. If the hot path is excessive, first cache static range endpoints and avoid repeated external reads; preserve the metric and tests. Do not silently weaken accounting to reach a benchmark.

### 16.4 Test evidence

`docs/TEST_RESULTS.md` must contain tool versions, commit, commands, outcomes, named invariants, relevant seeded vectors, and known gaps. Include a failing-shortfall case and an unsuccessful-repair case in the demo test suite. A happy path alone cannot substantiate a financial settlement contract.

## 17. Threat model and operating limits

| Threat | P0 response | Residual limit |
| --- | --- | --- |
| Manager earns against someone else's liquidity | Only bound vault may modify the protected pool | Does not measure liquidity in other pools |
| Manager manipulates displayed token order/decimals | Sorted addresses and explicit raw-unit targets | Symbols still require verified metadata |
| Momentary liquidity creates reward | Timestamp integration; no duration for same-timestamp flash liquidity | Final state before the next timestamp determines subsequent credit |
| Fake or manipulated pool price | Clear local-price metric; immutable initial price and fixed terms | P0 does not certify external-market fair value |
| Arbitrage pushes range out of service | Measurement changes; keeper attempts repair | Manager bears inventory costs; attacker may deliberately cause downtime |
| Compromised operator | Typed plans, fixed limits, no withdrawal or arbitrary calls | A malicious operator can still make allowed but economically poor rebalances |
| Reentrant token or caller | Approved ordinary assets, access checks, operation guards, pull claims | Unsupported tokens remain excluded |
| Flash-accounting intermediate state | Lifecycle actions require locked PoolManager | The hook's legitimate callbacks still run during unlock |
| Keeper downtime | Clock and settlement work without keeper | Active repair may stop and earnings decline |
| Manipulated checkpoint timing | Relevant pool mutations checkpoint automatically | Blockchain timestamp assumptions remain |
| Indexer omission or reorg | Canonical replay and direct contract reconciliation | Provisional UI history may change |
| Post-finalization double payment | Frozen entitlements and claim accounting | Payment-token censorship can still prevent a transfer |
| Dependency/API drift | Exact commits, shared remappings, compile gate | Upstream security advisories require future review |

P0 is a prototype with mock/local assets. A paid production deployment needs independent review of contract correctness and market incentives. In particular, “correctly measures an agreed metric” does not mean the metric cannot be economically gamed.

### 17.1 Spot-price manipulation and keeper behavior

An attacker could move the pool price before a repair, or make local depth appear useful at an economically irrelevant price. Expected-tick checks prevent stale execution; they are not an external oracle. An operator's offchain checks can improve its own decisions but cannot retroactively prove fair-price service to the buyer.

Do not introduce a fake “oracle protection” boolean. A production oracle-aware metric needs its own sampling, freshness, accounting, and failure rules, described in section 21.

### 17.2 No hidden guarantees

The buyer's maximum contractual spend is the escrow budget. The manager can lose more capital through adverse market movement than it earns in service fees. Manager exit causes future service loss and a prorated refund; P0 does not compensate consequential losses or slash a bond.

## 18. Deployment and operations

### 18.1 Environments

| Environment | Purpose | Network policy |
| --- | --- | --- |
| Anvil, chain 31337 | Required deterministic build and demo | Local PoolManager, mock WETH/USDC, local test accounts |
| Ethereum Sepolia, chain 11155111 | Optional public testnet proof | Official PoolManager, mock/demo assets, separately funded test wallets |
| Any mainnet | Outside P0 | Requires a separate production decision and validation |

The official deployment page listed Sepolia PoolManager as `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543` during research. Recheck the official registry before use, verify chain ID and nonempty code, and verify runtime compatibility. Addresses are not assumed identical across chains. [S20]

### 18.2 Deployment sequence

1. Build and record source revision, compiler settings, dependency hashes, and bytecode sizes.
2. Resolve token addresses, decimals, sorted order, raw-unit price, targets, terms, and policy limits.
3. Mine the hook address using the actual deployer, exact constructor arguments, and exact init-code hash.
4. Simulate the complete atomic bootstrap.
5. Deploy locally; optional testnet broadcast requires the intended funded wallet and explicit network selection.
6. Verify bindings, expected PoolId, initialization price, address mask, immutable terms, and operator role.
7. Fund the capital vault and establish qualifying positions.
8. Fund the service budget from the buyer and activate from the manager.
9. Save a deployment manifest and generate frontend/backend configuration from it.

Do not hardcode a universal CREATE2 deployer address without verifying that it exists on the target chain. Do not copy a local test deployment method that bypasses address validation into a public deployment script.

Keep the deployer small enough to satisfy runtime code-size limits. If embedding three creation bytecodes exceeds the limit, use a small atomic bootstrapper receiving the exact init codes as calldata, with resulting configuration checks before binding and initialization. Do not waive code-size limits to make the demo appear deployable.

### 18.3 Manifest and environment variables

Manifest fields: chain ID, network, deployment block, PoolManager, pool key, PoolId, hook, vault, escrow, deployer, token addresses/decimals, metric version, terms hash, policy hash, compiler, dependency revisions, source commit, and deployment transaction hashes.

Required configuration names:

```dotenv
CHAIN_ID=31337
RPC_HTTP_URL=http://127.0.0.1:8545
RPC_WS_URL=ws://127.0.0.1:8545
DEPLOYMENT_MANIFEST=deployments/31337.json
KEEPER_ENABLED=false
KEEPER_PRIVATE_KEY=
KEEPER_POLL_MS=5000
KEEPER_MAX_GAS_PRICE_WEI=
INDEXER_CONFIRMATIONS=0
INDEXER_DB_PATH=./data/pillar.sqlite
NEXT_PUBLIC_CHAIN_ID=31337
NEXT_PUBLIC_READ_API_URL=http://localhost:3001
```

The empty key and gas-price fields are configuration inputs, not values to invent. For non-local environments, configure an appropriate confirmation policy and secrets manager or protected runtime environment. No private key may use a `NEXT_PUBLIC_` prefix.

## 19. Codex implementation milestones

These are ordered work packages, not a claim about the actual Hookathon deadline. Finish each acceptance gate before expanding scope.

| Milestone | Work | Exit gate |
| --- | --- | --- |
| M0 — Compatibility | Inspect repo, scaffold contracts, pin dependencies, configure one core import graph, deploy minimal hook and real PoolManager | T-01 to T-04; record dependency closure and actual tool versions |
| M1 — Measurement | Implement bounded DepthMath, registry primitives, independent model, rounding and token-order fixtures | T-06 to T-10, T-32; explain every tolerance |
| M2 — Clock and escrow | Implement lifecycle, service clock, budget funding, settlement, claims, and early termination | T-11 to T-19; exact accounting vectors pass |
| M3 — Vault integration | Implement authenticated unlock flow, position custody, fee collection, lock-state guards, and withdrawal lifecycle | T-05, T-20, T-21, T-25, T-27, T-31 |
| M4 — Active repair | Implement typed rebalance plans, role limits, bounded strategy, cooldowns, and postconditions | T-22 to T-24; successful and failed real repairs |
| M5 — Security and cost | Stateful invariants, adversarial scenarios, gas snapshots, runtime code size, and recovery paths | Section 16 invariants; explain remaining risks and numeric gas budget |
| M6 — Automation | Implement operator keeper, receipt reconciliation, event replay, read API, and restart handling | T-28 and T-29; backend loss does not break onchain settlement |
| M7 — Interface | Implement wallet actions, current-depth view, service timeline, management panel, and settlement | T-30; no mocked financial values in connected mode |
| M8 — Reproducible demo | Add atomic deployment, manifests, ABI export, deterministic scenario, and optional Sepolia verification | One documented local workflow reproduces final accounting |
| M9 — Submission | Finish README, credits, actual integration inventory, tests, screenshots, and human-narrated video | Binary qualification checklist and a video under five minutes |

### 19.1 Milestone prompts

**M0–M1:** “Prove the dependency closure first. Implement DepthMath with an independent reference model and actual-core comparison tests. Do not add a reward transfer to the hook.”

**M2–M3:** “Implement the immutable mandate lifecycle and escrow conservation rules. Integrate the separate vault through authenticated unlock callbacks. Test same-timestamp changes and lifecycle calls attempted during unlock.”

**M4–M5:** “Implement actual bounded liquidity removal and addition. Demonstrate one repair and one insufficient-inventory failure. Run stateful invariants and measure hot-path gas before building more product surface.”

**M6–M8:** “Connect the keeper and dashboard to generated ABIs and recorded deployments. Reconcile all money and service values against chain reads. Make the demo restartable and deterministic.”

**M9:** “Prepare submission evidence from implemented functionality only. Identify reused code, actual partner integrations, tested commit, and current limitations. Do not claim a future integration for a prize.”

### 19.2 Status file format

Each requirement entry should contain its ID, implementation files, relevant tests, status (`not_started`, `in_progress`, `verified`, or `blocked`), evidence, and any deliberate deviation. Any change to the metric, custody model, payout formula, or trust assumptions requires an architecture decision entry and a document update.

Routine implementation choices do not need a new product decision. Material economic changes do.

## 20. Demo and Hookathon submission

### 20.1 Deterministic demo

Use two demonstrations, sharing the same deployed components:

1. **Accounting fixture:** reproduce the exact 3,600-second vector and 12,000 USDC payout calculation. Tests control timestamps and assert exact values.
2. **Market-management scenario:** create actual positions, perform a real swap that causes a shortfall, advance local time, run the keeper's real repair, advance time again, and settle using the measured duration. Compute expected amounts from the observed event timeline; do not force a fake exact total by directly changing hook storage.

The market scenario must retain enough idle assets for the planned repair and also offer a separate insufficient-inventory case. Save the transaction hashes, measured intervals, and settlement reconciliation as demo evidence.

### 20.2 Suggested video sequence

| Time | Content |
| --- | --- |
| 0:00–0:35 | Treasury problem and the service being purchased |
| 0:35–1:10 | Fixed terms and separate buyer budget / manager capital |
| 1:10–1:50 | Real pool, hook permissions, current directional depth |
| 1:50–2:40 | Swap causes shortfall; clock shows lost service time |
| 2:40–3:25 | Keeper executes a real rebalance and restores service |
| 3:25–4:15 | Finalize, show manager payment, platform fee, buyer refund |
| 4:15–4:50 | Tests, prior art, and the precise limits of the metric |

Use a human voice. Keep the exported video below five minutes and accessible without sign-in barriers for judges.

### 20.3 Judging alignment

| Criterion | Weight supplied by user | Evidence to present |
| --- | --- | --- |
| Original idea | 30% | Specific AMM service contract and why its implementation adds value despite existing SLAs |
| Unique execution | 25% | Bounded depth math, native state-change accounting, custody separation, and auditable settlement |
| Impact | 20% | Treasury buyer need, measurable spend, manager economics, and routing/gas limitations |
| Functionality | 15% | Actual callback integration, successful repair, failed-case handling, and invariants |
| Presentation | 10% | A clear service story with understandable evidence and correct units |

Do not predict a winning score. Strong presentation cannot compensate for an incorrect meter or an incomplete active-management loop.

### 20.4 Binary submission checklist

- Public GitHub repository and correct branch, unless Atrium has explicitly approved another arrangement.
- Functional new code created during this Hookathon; identify reused dependencies and earlier code.
- Valid v4 hook with implementation evidence.
- Human-narrated, accessible video no longer than five minutes.
- Sufficient tests and a basic interacting frontend for this planned submission.
- README lists **actual implemented** partner integrations with code locations, or states “No partner integrations.”
- Accurate cohort selection and project ID from the user's registration.
- Required progress updates submitted according to the actual event schedule.
- No copied workshop/project code presented as original work.

This document does not submit forms or establish current deadlines. Use the event's current forms and the user's project ID when those actions are requested.

## 21. Integrations and production roadmap

### 21.1 P0 integration inventory

Required technical dependencies: Uniswap v4 core, selected periphery utilities, OpenZeppelin hook scaffolding/security utilities, Foundry, and Viem. This specification has not implemented them yet. A dependency is not automatically an eligible sponsor integration.

After implementation, `docs/INTEGRATIONS.md` should list component, exact version, code path, exercised test/demo, deployment if applicable, and independently confirmed prize eligibility. The final submission README must describe only what exists.

### 21.2 Optional automation integration

Reactive is the one optional external automation candidate worth evaluating after P0. It could react to a shortfall event and trigger an already bounded repair path. It must not receive unrestricted management or withdrawal powers.

Before implementing it, verify the exact supported source/destination networks, current library/compiler requirements, callback funding, and source authentication. Current Omni documentation uses system-submitted callbacks and requires verification of both the callback proxy and the authorized originating reactive contract. Legacy RVM examples differ. [S11]

Do not mix the two APIs. If the chosen adapter requires a different Solidity compiler, build it as a separate package against a narrow interface rather than changing the compiler of the pinned core deployment. Preserve nonce, deadline, current-state validation, and duplicate-delivery handling.

A local mock proves interface behavior; it does not by itself prove a live partner integration. Demonstrate the real supported path before claiming the track. No sponsor is mandatory for the core product.

### 21.3 Oracle-aware service as a separate metric version

Before using real treasury budgets, evaluate a metric that requires the pool price to remain within an accepted distance from an independent reference. This requires more than calling `latestRoundData()` during swaps.

Chainlink documentation exposes answer decimals and update timestamps, describes heartbeat/deviation-driven updates, and requires consumers to set acceptable freshness limits. L2 consumers must also handle relevant sequencer status and recovery conditions where supported. [S21, S22]

The difficult part is **time attribution**. Pool state can remain unchanged while the outside reference changes. A valid sample now cannot prove that an entire idle interval was valid. A future design must specify observation frequency, sample validity windows, handling of missing observations, and whether it promises sampled rather than continuous compliance. It must not pay retroactively across unknown intervals.

Other requirements include positive/nonfuture feed values, correct decimal and price orientation conversion, feed-specific heartbeat limits, depeg handling for quote assets, unavailable feeds, stale data, network outages, and how measurement failures affect payments without unnecessarily freezing swaps. Do not assume every long-tail token has a suitable feed.

### 21.4 Further production work

1. Review market manipulation, griefing incentives, and manager exit economics with real traces.
2. Validate treasury demand and manager pricing through a small agreed pilot.
3. Add external inventory rebalancing only with explicit route permissions, slippage protections, and inventory-risk accounting.
4. Design bonded commitments only after defining an objective breach, compensation cap, and funding source.
5. Add public depositors only with a separate share/NAV/withdrawal design and manager permission model.
6. Independently audit custom contracts and deployment tooling; review dependency notices and licenses.
7. Establish monitoring, upgrade/migration policy, incident procedures, and chain-specific operating budgets.

## 22. Decision register and remaining validation

| Decision | Chosen default | Why |
| --- | --- | --- |
| Name | Pillar | Communicates an explicit liquidity agreement |
| Purchased metric | Two-sided contiguous net-input capacity | Concrete, bounded, and computable from local core state |
| Price basis | Canonical local pool price | Makes the P0 proof precise; no unsupported oracle claim |
| Provider attribution | One vault is the only LP caller | Avoids paying a manager for unrelated LP capital |
| Capital ownership | Manager owns capital | Avoids premature public-vault accounting |
| Payment | Original-duration prorating | Simple conservation and early-exit behavior |
| Bond | Excluded from P0 | Prevents unsupported compensation and slashing promises |
| Hook flags | Seven, including initialization guard | Protects pool setup as well as measurement |
| Active strategy | Remove/add with idle inventory | Demonstrates actual management with bounded permissions |
| Automation | Operator keeper first | Reproducible without an unverified sponsor dependency |
| Chain | Anvil first; optional Ethereum Sepolia | Local determinism and an officially listed public deployment |
| Deployment model | Non-upgradeable per-mandate stack | Limits mutable economic authority |
| Frontend/backend | Separate directories | Clear ownership and replaceable offchain services |

Remaining empirical questions: acceptable swap overhead, sufficient inventory buffer for repair, treasury willingness to accept pool-relative service, manipulation cost versus service payout, manager willingness to commit capital for the offered term, and demand for a second mandate after a pilot. These need measurements or customers; they cannot be resolved by writing a more confident README.

The implementation may start with all defaults above. Do not block M0 on commercial validation, a sponsor decision, or domain registration.

## 23. Sources

Sources were reviewed on 28–30 October 2026. Primary source facts inform the design; the requirements, calculations, and proposed interfaces are Pillar design decisions. Mutable documentation should be rechecked before deployment. The exact dependency commits above are the reproducibility baseline.

| ID | Primary source | Use and evidence status |
| --- | --- | --- |
| S1 | [dYdX: Long Tail Market Making Services](https://dydxgrants.com/grants/long-tail-market-making-services) | Historical funded commercial precedent; not a current price quote |
| S2 | [Vega: liquidity fees and SLA specification](https://github.com/vegaprotocol/specs/blob/master/protocol/0042-LIQF-setting_fees_and_rewarding_lps.md) | Historical protocol design for fulfillment time and penalties |
| S3 | [Merkl technical overview](https://docs.merkl.xyz/merkl-mechanisms/technical-overview) and [scoring](https://docs.merkl.xyz/merkl-mechanisms/scoring) | Time-weighted tracking and offchain reward computation |
| S4 | [Tokemak v2 marketplace design](https://medium.com/tokemak/tokemak-v2-introducing-lmps-autopilot-and-the-dao-liquidity-marketplace-86b8ec0656a) | Published liquidity-rental design; current deployment not verified |
| S5 | [Uniswap v4 hooks](https://developers.uniswap.org/docs/protocols/v4/concepts/hooks) | Pool attachment, callbacks, and address permissions |
| S6 | [Pinned Hooks.sol](https://github.com/Uniswap/v4-core/blob/d153b048868a60c2403a3ef5b2301bb247884d46/src/libraries/Hooks.sol) | Inspected source: permission bits, self-call skipping, zero-delta dispatch |
| S7 | [Pinned StateLibrary.sol](https://github.com/Uniswap/v4-core/blob/d153b048868a60c2403a3ef5b2301bb247884d46/src/libraries/StateLibrary.sol) | Inspected source: pool/position reads and position keys |
| S8 | [Pinned PoolManager.sol](https://github.com/Uniswap/v4-core/blob/d153b048868a60c2403a3ef5b2301bb247884d46/src/PoolManager.sol) and [flash accounting](https://developers.uniswap.org/docs/protocols/v4/concepts/flash-accounting) | Inspected source: unlock lifecycle, deltas, and fee-inclusive caller delta |
| S9 | [Pinned OpenZeppelin BaseHook](https://github.com/OpenZeppelin/uniswap-hooks/blob/bd5287c4a9f5c22c2393f7587a9b357662916115/src/base/BaseHook.sol) and [base documentation](https://docs.openzeppelin.com/uniswap-hooks/base) | Inspected source: callback guards and operation-type imports |
| S10 | [Atrium Request for Hooks](https://atriumacademy.notion.site/atrium-academy-request-for-hooks) | Supplied by user; inaccessible during research; not evidence of a verified sponsor roster |
| S11 | [Reactive overview](https://dev.reactive.network/), [reactive contracts](https://dev.reactive.network/reactive-contracts), and [callback contracts](https://dev.reactive.network/callback-contracts) | Current/legacy interface distinction and authentication; optional future integration only |
| S12 | [Pinned SqrtPriceMath.sol](https://github.com/Uniswap/v4-core/blob/d153b048868a60c2403a3ef5b2301bb247884d46/src/libraries/SqrtPriceMath.sol) | Inspected source: Q96 amount-delta helpers and rounding |
| S13 | [Pinned TransientStateLibrary.sol](https://github.com/Uniswap/v4-core/blob/d153b048868a60c2403a3ef5b2301bb247884d46/src/libraries/TransientStateLibrary.sol) | Inspected source: lock-state and currency-delta reads |
| S14 | [Pinned CurrencySettler.sol](https://github.com/OpenZeppelin/uniswap-hooks/blob/bd5287c4a9f5c22c2393f7587a9b357662916115/src/utils/CurrencySettler.sol) | Inspected source: token settlement/take helpers |
| S15 | [OpenZeppelin v1.1.1 tree metadata](https://api.github.com/repos/OpenZeppelin/uniswap-hooks/git/trees/v1.1.1?recursive=1), [tag metadata](https://api.github.com/repos/OpenZeppelin/uniswap-hooks/git/ref/tags/v1.1.1), and [core original tag](https://api.github.com/repos/Uniswap/v4-core/git/ref/tags/v4.0.0) | Retrieved exact commits and dependency gitlinks; no claim of a completed Pillar build |
| S16 | [Foundry releases](https://github.com/foundry-rs/foundry/releases) and [stable-release API](https://api.github.com/repos/foundry-rs/foundry/releases/latest) | API reported v1.8.6, published 21 October 2026, during research |
| S17 | [Viem simulateContract](https://viem.sh/docs/contract/simulateContract) and [readContract](https://viem.sh/docs/contract/readContract) | Implementation references; verify pinned client API during scaffolding |
| S18 | [Next.js installation](https://nextjs.org/docs/app/getting-started/installation) | Current framework setup reference |
| S19 | [Foundry invariant testing](https://getfoundry.sh/forge/invariant-testing/) | Retrieved official page for handler/invariant workflow |
| S20 | [Official Uniswap v4 deployments](https://developers.uniswap.org/docs/protocols/v4/deployments) | Network-specific addresses; reverify before broadcasting |
| S21 | [Chainlink Data Feeds API](https://docs.chain.link/data-feeds/api-reference) and [overview](https://docs.chain.link/data-feeds/overview) | Future oracle freshness and answer semantics |
| S22 | [Chainlink L2 sequencer feeds](https://docs.chain.link/data-feeds/l2-sequencer-feeds) | Future network-specific uptime/freshness considerations |

The UHI11 theme, judging weights, binary requirements, and video rules in this document come from the material supplied by the user in this conversation. Current deadlines, prize tracks, and submission forms still require confirmation from the event's official communications.
