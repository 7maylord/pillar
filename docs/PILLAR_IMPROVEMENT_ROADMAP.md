# Pillar improvement roadmap: proving the advantage

Date: 2026-11-16, updated 2026-11-20  
Status: Proposed work; implementation and economic validation pending. The
curator-layer scope below is planned. Execution detail lives in
[the production implementation plan](PRODUCTION_IMPLEMENTATION_PLAN.md).

Pillar is now the name used throughout the repository, contracts, and interface.
It records the improvements agreed for future reference after the UHI11 theme
assessment. It supplements the [original specification](../PILLAR_README_PRD_TRD.md);
it does not change the current contract behavior or mark new features complete.
Any implementation must reconcile affected requirements in that specification
and update [implementation status](IMPLEMENTATION_STATUS.md) with actual evidence.

## 1. Product direction and claims

Position Pillar as a way for treasuries to commission managed Uniswap v4
liquidity, with bounded operator rebalancing and payments tied to measured
two-sided depth uptime.

The main hypothesis to test is:

> For the same starting capital and liquidity mandate, Pillar's managed strategy
> can maintain two-sided depth longer than static liquidity. Its settlement
> mechanism prevents the treasury from paying for periods when the contracted
> depth is absent.

Treat these as separate claims:

| Claim | Current basis | Evidence still needed |
| --- | --- | --- |
| Management advantage | Real position repairs and a working keeper | Comparative uptime, capital usage, and execution costs |
| Payment advantage | Settlement is proportional to qualifying time | Controlled comparison against fixed payment on the same service trajectory |
| Useful market liquidity | Conservative local curve-capacity measurement | Comparison with depth near an external reference price |
| Sustainable manager economics | Manager receives service compensation and pool fees | Net result after inventory changes, execution costs, and capital contributions |
| Curator accountability | Bounded operator permissions, metered settlement, exit rights | On-chain record of realised fees, qualified uptime, repair outcomes and capital at risk, attributable to a named manager |
| Curator authorisation | Single designated operator with contract-enforced bounds | Manager-signed intents verified on-chain, so relaying a repair does not require trusting a keeper |
| Curated capital | One manager funds its own capital | Followers can subscribe to a mandate through shares with pro-rata accounting and fair-value exit |

A refund demonstrates payment accountability; it does not demonstrate better
liquidity. Higher LP returns, guaranteed continuity, external price fairness, and
commercial viability remain unproven. Do not infer them from passing tests.

The [public Atrium UHI11 brief](https://blog.atrium.academy/uniswap-hook-incubator-2025-wrapped)
includes managed vaults, automated rebalancing, and performance-related strategy
infrastructure. This supports the theme connection. The linked LMS judging rules
and Request for Hooks page were inaccessible during the assessment; full event
eligibility was not independently verified.

## 2. Criticisms this roadmap addresses

| Current limitation | Improvement direction |
| --- | --- |
| One designated manager supplies its own capital; limited curation functionality | Present an explicit manager mandate, bounded delegation, a verifiable performance record, and optional follower shares |
| Bounds are compile-time constants folded into a `policyHash`, with a single bound pool | Versioned, stored policy exposing max tick shift, max fraction moved per epoch and approved pool, changeable only through a timelocked migration |
| Rebalance authority depends on a trusted operator | EIP-712 manager-signed intents verified against the active policy; the keeper becomes a relayer |
| No manager-level performance history | Append-only on-chain curator registry and a dashboard leaderboard sourced from existing events |
| Planner always proposes one 240-tick range using the first position's liquidity | Evaluate ranges and liquidity amounts against the actual depth mandate |
| Normal repair can become impossible beyond the historical center-shift cap | Design a separately authorized manager recovery path |
| Repairs cannot obtain missing token inventory | Plan reserves before activation and expose operational deficits |
| Local-price depth may be economically unattractive | Measure external-reference execution quality separately and evaluate the gap |
| Manager may exit early without an additional penalty | Describe metered availability with refunds accurately; defer bonded continuity guarantees |
| Demo proves one repair and settlement, without a passive comparison | Build reproducible comparative experiments before claiming an advantage |

Current implementation anchors: [planner](../backend/src/strategy/planner.ts),
[keeper](../backend/src/keeper/keeper.ts), [vault](../contracts/src/PillarVault.sol),
[hook](../contracts/src/PillarHook.sol), [escrow](../contracts/src/ServiceEscrow.sol), and
[scripted demo](../contracts/scripts/demo.ts). Existing constraints are documented in
[rebalancing](REBALANCING.md) and [security](SECURITY.md).

## 3. First priority: a fair benchmark

Build the benchmark before changing the strategy so the current behavior remains
an explicit baseline.

### Comparison configurations

1. Static narrow-range liquidity.
2. Static wider-range liquidity.
3. Current Pillar recentering strategy.
4. Improved mandate-aware Pillar strategy, once implemented.

Give each configuration the same total starting capital, including idle reserves,
under the same mandate and disclosed initial token allocation. Count and value
all later top-ups. Keep unused assets in the comparison; do not hide reserve
requirements by reporting only capital deployed into positions.

Use the same external price paths and trading assumptions, rather than forcing
identical pool ticks or swap sizes across different liquidity configurations.
Document the arbitrage model, execution timing, fees, gas assumptions, and
valuation convention. Label modeled results separately from real-core execution
evidence; reconcile representative strategy transitions against actual contracts.

### Required scenarios

| Scenario | Question |
| --- | --- |
| Quiet market | Does management add unnecessary cost? |
| Oscillating prices crossing range boundaries | Does repeated repair improve uptime enough to justify churn? |
| Persistent upward and downward trends | Can the strategy sustain depth as inventory changes? |
| Sudden price jump, including beyond the normal shift cap | How long is recovery delayed, and what authority is required? |
| Inventory exhaustion | How does the strategy fail, and how much additional capital would recovery require? |
| High execution costs or delayed keeper responses | Does the management benefit survive operational friction? |

Use fixed seeds and versioned parameters for reproducibility. Separate tuning
scenarios from evaluation scenarios; do not choose all thresholds from the final
demo path. Report unfavorable results and parameter sensitivity.

### Metrics and interpretation

| Metric | Definition or reporting rule |
| --- | --- |
| Qualifying uptime | Qualifying seconds divided by the original service duration |
| Longest continuous shortfall | Longest interval below either required directional target |
| Treasury spend per qualifying hour | Earned service expenditure, including its platform share, divided by delivered hours; report zero-service cases as undefined, not zero |
| Capital required for target uptime | Separate capital sweep using a fixed target; include reserves and top-ups |
| Repair cost | Attempted/successful repairs, failed transaction costs, and execution assumptions |
| Trader overhead | Additional swap execution costs, reported separately from manager costs |
| Manager net result versus holding | Mark portfolio and cash flows at the same external prices; include service earnings, LP fees, costs, and contribution timing without double-counting fees |
| External-reference depth | Capacity available within a disclosed band around the external reference price |

Keep the equal-capital experiment separate from the capital sweep. State whether
treasury transaction costs are included in cost metrics and show them separately
when excluded. For manager economics, value any top-up identically in the holding
counterfactual. State treatment of early exits and terminal asset valuation.

Run fixed-payment and metered-payment accounting over the **same service
trajectory** to isolate payment effects. This does not establish how a manager
would change behavior under different compensation incentives.

Acceptance: one reproducible command produces scenario-level machine-readable
results and a readable comparison, with provenance, assumptions, failures, and
all baselines. Numeric improvement thresholds must be set before final evaluation;
none are claimed or fixed by this document.

## 4. Second priority: mandate-aware planning

Replace the fixed recentering proposal with a small, explainable candidate
evaluation process:

1. Evaluate a bounded set of policy-compliant range widths.
2. Calculate required liquidity for both directional depth targets, with an
   explicit configurable buffer and conservative rounding.
3. Calculate token requirements, removable principal, reserves, and capital usage.
4. Reject candidates outside inventory, position, or contract policy limits.
5. Estimate execution cost and simulate feasible candidates before submission.
6. Choose using a documented objective and record the decision rationale.

Initial objective: meet the depth mandate with the least committed capital while
maintaining the chosen depth buffer. Test whether wider ranges justify additional
capital through reduced repair frequency. Do not describe a static buffer as a
forecast or assume that minimum deployed capital maximizes profit.

Add preventive evaluation when the weaker directional capacity approaches its
target. Use hysteresis and the existing cooldown to avoid repeated actions around
the trigger. Define a hold decision when no candidate offers a justified repair;
do not equate every feasible transaction with an economically useful transaction.

Acceptance:

- Candidate sizing responds to actual target amounts and available inventory.
- Every submitted plan satisfies existing nonce, deadline, drift, custody,
  contribution, and depth postconditions.
- The decision record exposes chosen width, required capital, depth buffer,
  estimated cost, rejected alternatives, and reasons for inaction.
- Quiet, oscillating, trending, and infeasible cases are covered.
- Comparison with the original planner uses the same benchmark assumptions.

## 5. Third priority: controlled recovery and reserve planning

### Large-move recovery

The current validator requires the main range to center on the current aligned
tick while bounding its shift from the prior main center. Large moves can make
those conditions incompatible. Intermediate moves cannot bypass the centering
requirement. See [the existing policy](REBALANCING.md).

Design a separate, manager-authorized recovery path for exceptional moves.
Preserve limited operator authority, exact simulation, deadlines, inventory and
contribution bounds, and qualifying-depth postconditions. Recovery must not
permit arbitrary external calls or silently weaken normal operator permissions.
Specify exceptional price/shift bounds before implementation; manager approval
alone does not establish price fairness.

Acceptance: demonstrate a move blocked by normal repair, rejection of an
unauthorized recovery, and successful authorized recovery when feasible. Show
time awaiting manager intervention and the resulting unpaid interval. Failure
must revert atomically. Do not call this fully autonomous recovery.

### Reserve planning

Before activation, show estimated token reserves needed under the selected
stress scenarios. During service, expose token-specific repair deficits and the
additional capital required. Clearly label estimates and their scenario limits.

Acceptance: reproduce both reserve-sufficient and exhausted cases, account for
top-ups in benchmarks, and explain why repair was skipped. Prioritize this over
adding an external inventory-swap router.

## 6. Validate the meaning of useful depth

Report contract-qualifying local depth and external-reference depth separately.
Measure intervals when the contract pays even though the pool is unattractive
relative to the reference market. Define the reference source, price band,
freshness assumptions, and missing-data treatment in benchmark configuration.

If the gap is material, reconsider the settlement metric before making stronger
commercial claims. An onchain price-validity condition would need a separate
design covering oracle selection, freshness, deviation, outages, and time
attribution. An offchain chart alone does not alter contract payouts. External
price changes can occur without pool callbacks, so an oracle gate cannot simply
inherit the current cached service-clock semantics without analysis.

Acceptance: show at least one divergence scenario, report both metrics without
conflating them, and record the decision to retain the narrow metric or design
additional settlement conditions. The materiality threshold remains to be set.

## 7. Comparative interface and demo

Present the mandate, the selected manager, operator permissions, strategy choice,
and performance record. Add comparisons for uptime, longest shortfall, capital,
treasury expenditure, repair costs, and manager economics. Identify estimates,
modeled results, and values verified against contracts.

Demo sequence:

1. Show identical starting capital and the liquidity mandate for each baseline.
2. Apply a disclosed market path that creates a shortfall.
3. Explain the planner's selected repair and its inventory and cost requirements.
4. Show restored depth and compare it with the passive configurations.
5. Demonstrate an unrecoverable interval and the cessation of service earnings.
6. Reconcile settlement and show final comparative economics, including losses.

Acceptance: a viewer can determine where Pillar wins, what that improvement costs,
and where a passive configuration performs better. No illustrative numbers may be
presented as benchmark results.

## 8. Delivery order, deferred scope, and decision gates

| Order | Deliverable | Status |
| --- | --- | --- |
| 1 | Benchmark harness and existing-strategy baselines | Proposed |
| 2 | Mandate-aware candidate planner and preventive trigger | Proposed |
| 3 | Controlled recovery and reserve planning | Proposed; contract design required |
| 4 | Comparative dashboard, evidence, and demo | Proposed |
| 5 | Versioned policy, signed intents, migration, registry, follower shares | Proposed; see section 9 and [the production plan](PRODUCTION_IMPLEMENTATION_PLAN.md) |

External-reference measurement belongs in the benchmark from the start. An
onchain oracle-based settlement change is a separate decision gate, not an
implicitly authorized addition to the current metric.

Public depositor shares, strategy migration, signed intents and a curator
performance registry are no longer deferred; they are specified in section 9
and sequenced in the production implementation plan. Still deferred:
curator marketplaces, reputation-based capital allocation, external swap
routing, oracle-gated settlement, bonds/slashing, HWM performance fees, and ML
strategy claims. One selected manager, a clear mandate, bounded delegation and
verifiable performance remain the core proposition; follower shares are an
optional layer on that base, not a new asset-management product.

Before implementation, resolve candidate widths, buffer and hysteresis values,
cost/hold rules, benchmark reference data and arbitrage assumptions, quantitative
success thresholds, and exceptional recovery bounds. Record those choices with
the experiments rather than retrospectively selecting favorable settings.

If management does not improve the measured outcomes, narrow the claim to
verifiable liquidity-service procurement and revise the strategy based on the
evidence. If uptime improves but manager economics remain poor, report that
tradeoff. Neither outcome should be hidden by highlighting refunds alone.

## 9. Curator-layer features (UHI11 white space)

The UHI11 brainstorm identifies four ideas with zero matches across 759 past
submissions: signed-intent rebalancing, bounded curator permissions, an on-chain
curator track record, and strategy version migration. Follow-the-manager vaults
are lightly explored. These are additions to the current prototype, not a
replacement for its measured-service metric or its bounded single-pool model.

### 9.1 Bounded permissions as versioned policy

Turn the current compile-time constants (`MIN_WIDTH`, `MAX_WIDTH`,
`MAX_CENTER_SHIFT`, `MAX_TICK_DRIFT`, `COOLDOWN`, `MAX_PLAN_LIFETIME`) into a
stored `Policy` struct with a version. Add explicit `maxFractionMoved` and
`approvedPool` fields. Default values must reproduce today's behavior so the
existing 102 Solidity tests remain a regression baseline. The `policyHash` in
the manifest becomes the digest of the active policy and version.

Every later feature depends on this: signed intents are checked against the
policy, migration changes its version, the registry records it, and follower
shares rely on it to constrain the manager they follow.

Acceptance: all existing plan-validation tests pass unchanged with defaults;
each new field has boundary tests; an unapproved pool or over-limit fraction is
rejected before any core mutation.

### 9.2 Manager-signed rebalance intents

Add an EIP-712 path in `PillarVault` for the manager to sign a `RebalancePlan`
off-chain. The domain binds the verifying contract, chain ID, policy version and
nonce; verification reuses the existing deadline, tick-drift, range, inventory,
contribution and postcondition checks. A relayer submits the signed plan and
cannot alter it; the existing operator path remains as an explicit fallback that
the manager can revoke.

Acceptance: valid signature executes; wrong signer, wrong chain, wrong policy
version, replayed nonce, expired plan and tampered targets revert; gas cost is
reported against the operator path.

### 9.3 On-chain curator track record

Add an append-only `CuratorRegistry`. At service settlement the hook/escrow
commit an epoch record for the manager: qualified seconds, requested versus
delivered mandate, repairs attempted and succeeded, realised pool fees, capital
contributed, and active policy version. The indexer aggregates registry events
into a leaderboard and the dashboard presents it. Metrics derived from external
prices, including IL versus an external holding, are explicitly out of scope;
inventory changes are labelled as mark-to-pool, not fair-value performance.

Acceptance: records are attributable to the bound manager, cannot be rewritten,
and survive keeper outages; the leaderboard is reproducible from chain events
alone; a viewer can distinguish measured records from modelled comparisons.

### 9.4 Strategy version migration

Use the versioned policy from 9.1. A manager schedules a new policy with a
timelock and a depositor opt-out window, then atomically activates it without
withdraw-and-redeposit. Escrow terms, manifest verification and the indexer must
reference the active version. Full migration between two live vault/hook stacks
remains out of scope for this version.

Acceptance: migration before the timelock reverts; an opted-out depositor keeps
the old policy and can exit; activation is atomic and produces an auditable
event; settlement and manifest verification remain consistent across versions.

### 9.5 Follow-the-manager shares

Add a share vault whose holders follow one manager's mandate pro rata. The
manager book remains the existing `PillarVault`; the share vault holds a claim on
that book, so a rebalance is mirrored by accounting rather than by duplicating
positions per follower. Use virtual-share protection and `PillarLens` for
redemption pricing. Do not copy positions one-for-one per follower, do not
introduce an external price oracle, and do not promise performance fees.

Acceptance: two depositors receive proportional shares; a repair changes both
pro rata; redemption at fair value works while the manager is offline; share
inflation and single-block manipulation are covered by negative tests.

### 9.6 Ordering

The dependency order is 9.1 → 9.2/9.4 → 9.3 → 9.5. The track record can be
designed early but only fully populated once signed intents and migration exist,
because those produce the authorization and version data the registry reports.
Follower shares come last because they depend on every other guarantee.

## 10. Reference assessment evidence

During the preceding assessment, the following targeted checks passed:

- `forge test --root contracts --offline --match-path test/integration/Rebalance.t.sol --fuzz-seed 0xd3e7`:
  18 tests, including a 512-run fuzz test.
- `node --import tsx --test backend/test/planner.test.ts backend/test/keeper.test.ts`:
  five tests.

These results concern the existing implementation. They are not evidence that
the proposed improvements exist, that the economic hypotheses are proven, or
that the complete system has been audited.
