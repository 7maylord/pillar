# M2 clock and escrow

`PillarHook.sol` combines the M1 registry and depth math with the authoritative
service clock. `ServiceEscrow.sol` owns only the prepaid service budget and payout
entitlements. They are non-upgradeable. Constructor configuration has no editing
path; the hook's vault, escrow and complete terms hash bind once through its fixed
bootstrapper. `ServiceAccounting.sol` contains bounded clock and payout arithmetic.

The M2 tests use a real PoolManager and the actual hook/escrow contracts.
`contracts/test/fixtures/AccountingVault.sol` is a test-only position owner/router, with an
authenticated unlock callback and an operation flag. It intentionally permits
capital movement during active service to exercise clock transitions. It is **not**
the M3 vault and must not be used as a product capital custodian.
The M3 stack tests in `Vault.t.sol` additionally exercise these contracts with
`PillarVault.sol`; see [vault custody](VAULT.md).

## Lifecycle and time attribution

The buyer funds once before the activation deadline. Both the buyer's exact debit
and escrow's exact credit must equal the fixed budget. Funding also requires the
hook and vault to be bound to this escrow; accepting funds for an unbound escrow
could otherwise strand a budget that its referenced hook refuses to seal.

Only the selected manager activates a funded, currently qualifying mandate, at or
before its activation deadline. The hook establishes the sole start/end schedule.
Before each swap or liquidity modification, it accrues the previous qualification
through `min(now, endTime)`. Afterwards it records the new measurement. Time before
activation and after expiry earns nothing; same-timestamp changes add no seconds.

Public checkpoints use the stored qualification and do not invent liquidity.
Projected seconds include an idle uncheckpointed interval but do not create a
payment entitlement. At expiry, anyone may finalize. A manager may terminate early;
the denominator remains the original term. Buyers may cancel before activation;
anyone may expire an unactivated mandate strictly after its deadline.

Activation, checkpointing and sealing reject both an unlocked PoolManager and a
vault with an operation in progress. Tests attempt these actions inside a real
`PoolManager.unlock` callback, including activation and early termination with the
correct manager identity. The hook's own legitimate pool callbacks remain usable
during unlock.

Sealing checkpoints cached qualification without a fresh depth calculation. It
freezes final clock data. Subsequent pool callbacks authenticate and maintain the
registry but skip depth recalculation. `getDepth()` marks cached measurements
inactive; `previewCurrentDepth()` separately recomputes current pool capacity.

## Settlement and claims

Settlement performs monetary rounding once:

```text
grossEarned    = floor(budget * qualifiedSeconds / originalDuration)
platformFee   = floor(grossEarned * platformFeeBps / 10000)
managerPayment = grossEarned - platformFee
buyerRefund    = budget - grossEarned
```

Finalization performs no outgoing token transfers. It stores fixed entitlements,
adding amounts when beneficiary addresses coincide. `claimFor(beneficiary)` is
permissionless but can pay only that beneficiary. Claims use SafeERC20,
checks-effects-interactions and a reentrancy guard; a failed transfer restores
that claim without blocking other beneficiaries. Outgoing balance checks reject
short or extra-debit transfers. Repeated finalization and claims cannot pay twice.

`totalFinalized - totalClaimed` is the outstanding liability. After terminal
settlement, anyone may recover only payment-token balance exceeding that amount,
always to the fixed buyer. Donations cannot increase the budget or payout rate.

## Verified vectors

For a 12,000 mock-USDC budget, 3,600-second duration and 5% platform share:

| Scenario | Credited seconds | Manager | Platform | Buyer refund |
| --- | --- | --- | --- | --- |
| Qualifying 1,000–1,600 and 2,200–4,600 | 3,000 | 9,500 | 500 | 2,000 |
| Same transitions, terminated at 2,800 | 1,200 | 3,800 | 200 | 8,000 |
| Full term, no pool activity | 3,600 | 11,400 | 600 | 0 |

The first vector is tested with real liquidity removal/addition and separately
with actual swaps causing and repairing a shortfall. No hook storage is directly
modified to fabricate qualification or elapsed service time.

## Scope still pending

The capital vault and active-repair policy are implemented in M3/M4. Atomic local
bootstrap is implemented; a production deployment asset allowlist remains future
work. A constructor cannot certify arbitrary ERC-20 behavior. Transfer checks
cover tested tax/false-return/reentrant cases;
rebasing and callback-bearing assets remain unsupported even if a particular
transfer happens to pass. Only local mock assets have been exercised.

Stateful campaigns, gas measurements, keeper/indexer, UI, and reproducible local
deployment are delivered by later milestones. Independent security review remains
outstanding. Timestamp service measurement still carries the local-price and
intra-block limits specified in the PRD.
