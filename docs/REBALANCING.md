# Active repair — M4

`PillarVault.rebalance(plan)` replaces the vault's positions through real
PoolManager remove/add operations. It never performs an inventory swap. Only the
manager or current operator may call it, and only during active, unexpired service.
Every accepted repair must finish with qualifying depth in both directions.

## Fixed policy

`PILLAR_RECENTER_V1` uses the PRD's local-demo defaults. These limits have no
setter. `policyHash` hashes the policy version, spacing, three-position count,
width/shift/drift/time limits and per-position liquidity cap in constructor order.

| Constraint | Rule |
| --- | --- |
| Pool | The constructor requires tick spacing 60; all actions use the bound pool |
| Positions | One to three nonzero, distinct target ranges |
| Range bounds | Valid global ticks, aligned to spacing; width 240–12,000 ticks |
| Liquidity | Positive absolute values, each at most core's per-tick cap; core also checks shared-tick aggregate limits |
| Main target | First target; symmetric about `floor(currentTick / 60) * 60` |
| Global edges | Clamp the main center inward enough to keep its full width inside usable ticks |
| Main width | Multiple of twice the spacing, so both endpoints remain aligned |
| Center shift | Each target's center stays within 600 ticks of the previous main center |
| Drift | Current tick differs from the plan's expected tick by at most its chosen tolerance, capped at 60 |
| Deadline | Inclusive; between now and now + 60 seconds at execution |
| Cooldown | Next repair at or after last successful repair + 60 seconds |
| Postcondition | Cached measurement is active and both depth targets qualify |

The previous main position is the first nonzero registry entry. Replacements remove
all existing positions before adding the target list in order; the first target
therefore becomes the next main position. Optional supporting ranges follow the
same width, liquidity and center-shift limits. Center comparisons use doubled centers
to avoid rounding half-tick values.

Signed alignment uses floor division: ticks -1 and -60 align to -60, -61 aligns to
-120, and 0 through 59 align to 0. Boundary tests call the same policy validator
against actual seeded positions. They do not claim that two-direction qualifying
service is feasible at the global price extremes.

## Plan and transaction semantics

`RebalancePlan` contains `nonce`, `deadline`, `expectedTick`, `maxTickDrift`, a list
of `Target(lower, upper, liquidity)`, `maxAmount0/1` and `minIdle0/1`.
Liquidity values are absolute desired amounts, not signed deltas.

`maxAmount0/1` bound the positive decrease in each vault wallet balance across the
whole operation. Removed principal and collected fees are already internal credits,
so the limits apply to **net** wallet contribution. `minIdle0/1` set the minimum
wallet balances after settlement. Both bounds are inclusive and use raw token units.

The vault validates policy before unlock and binds the entire encoded plan to the
authenticated callback. The callback removes up to three old positions, adds up to
three targets, and settles each net currency delta once. The hook observes every
intermediate state at the same timestamp, which cannot create or lose elapsed seconds.
Postconditions run after core relocks, with the vault operation guard still set.

On success `Rebalanced` records the consumed nonce, caller, execution tick and final
idle balances. The nonce increments once and `lastRebalanceAt` records the timestamp.
Any failed check reverts the entire transaction, including earlier token transfers,
hook checkpoints, position changes and events. `NeedsInventory` means the available
inventory could not fund a required net debit; a manager top-up can enable a retry.

## Operator control and readiness

`setOperator` is manager-only. Each call advances `operationNonce`, including a
disable or reassignment to the same address, invalidating prepared plans. It does
not reset cooldown or stop the service clock. A former operator immediately loses
rebalance and fee-collection access. The operator cannot change policy, custody
destinations or economic terms, deposit, seed/unwind positions, withdraw, or
activate/terminate service. Collected fees always return to the vault.

`canRebalance()` returns `(status, nonce, nextAllowedAt)`. Status is `Ready`,
`Unbound`, `Busy`, `CoreUnlocked`, `NotActive`, `Expired` or `Cooldown`. It does not
validate a candidate plan, check caller authorization or promise that inventory or
market state will remain unchanged. The keeper simulates the exact call before
broadcasting and reconciles its receipt or replacement before considering another.

Before simulation, the keeper conservatively estimates the target's token needs
against idle balances plus removable position principal at the pinned snapshot
block. Required nonzero token amounts include four raw units of rounding headroom.
An estimated deficit skips the transaction as `insufficient-inventory`; the exact
vault simulation remains authoritative because fees and core rounding can change
the final deltas. The read API exposes this decision and both token deficits at
`/mandates/:escrow/management`.

## Evidence and limits

`Rebalance.t.sol` adds 18 tests, including 512 real-core repairs across both price
directions. A shortfall at timestamp 1,600 is repaired by the operator at 2,200;
finalization at 4,600 yields 3,000 qualifying seconds and the exact 9,500 / 500 /
2,000 manager/platform/refund vector for a 12,000 budget. Tests cover three-position
replacement, internal-credit funding, missing inventory and top-up, rollback of
postconditions, exact boundary acceptance, invalid ranges, stale plans, cooldown,
role revocation and reentrant calls during transfers.

The fixed shift cap can make a large price move unrepairable in one allowed operation.
The manager may accept nonpayment or terminate and recover capital. Rebalancing
cannot manufacture missing inventory. A compromised operator can still choose an
economically poor plan within policy and consume gas or rounding dust; the manager
can disable it. The implementation removes/re-adds all positions, even retained
ranges, and does not optimize unchanged-position churn.

The later M5–M8 work adds stateful campaigns, the numeric gas budget, keeper,
dashboard, and reproducible deployment/demo. All tests and demonstrations use
local mock assets; no public deployment or independent audit is implied.
