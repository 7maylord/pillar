# Capital vault — M3/M4

`contracts/src/PillarVault.sol` owns positions directly in the pinned real
PoolManager. The fixed manager owns all capital; there are no shares, public
deposits, arbitrary destinations or router calls. Pool assets held here remain
separate from the service budget in `ServiceEscrow`, even when a pool token is
also the payment token.

## Binding and current API

The constructor fixes PoolManager, hook, manager and bootstrapper and copies the
hook's pool key. Deployment binds hook → vault/escrow, then vault → escrow, then
initializes the pool. `bindEscrow` is bootstrapper-only, one-time, and checks the
reciprocal bindings, pool, manager and complete terms hash. Capital operations
require the completed bindings.

Deposits, setup, exit and operator replacement are manager-only. The manager or
current operator may collect fees and submit active repair plans:

| Method | Behavior |
| --- | --- |
| `deposit(amount0, amount1)` | Pulls exact amounts from the manager; available during service |
| `addLiquidity(lower, upper, liquidity)` | Establishes/increases a position only before activation and before cancellation; deterministic salt and hook registry enforce the range and three-position limits |
| `collectFees()` | Pokes each live position with zero liquidity delta and takes fees into the vault |
| `unwind()` | Removes every live position before activation or after terminal sealing |
| `withdraw(amount0, amount1)` | Sends idle assets only to the fixed manager, before activation or after terminal sealing |
| `setOperator(address)` | Manager replaces the operator; zero disables it; increments the operation nonce |
| `rebalance(plan)` | Manager/operator submits a bounded active repair; must restore/retain qualifying depth |
| `canRebalance()` | Returns readiness reason, next nonce and cooldown time; execution can still race |

At expiry the service remains locked until anyone finalizes. For early exit the
manager calls `terminateEarly`, then `unwind`, then `withdraw`. None of these steps
requires a service recipient to claim. Failed claims cannot hold capital hostage.
Cancellation/expiry before activation also permits capital exit. An empty unwind
or fee collection is harmless; deposits and withdrawals may use zero for either asset.

## Authenticated unlock and settlement

The operation guard covers both PoolManager operations and deposit/withdraw token
transfers. Every entry requires a locked PoolManager. The vault hashes its internally
encoded operation, calls `unlock`, and accepts a callback only from that exact
PoolManager while the operation is pending and the payload hash matches. It consumes
the hash before making external calls, preventing nested or replayed callbacks.

The hook's registry supplies up to three live positions for collection/unwind. Core
callbacks continue to checkpoint, authenticate, and refresh authoritative positions.
After the modifications the vault reads its actual transient net currency deltas:

- Negative: sync the currency, transfer exactly the debt, and call `settle`.
- Positive: call `take` with the vault as the recipient.
- Both final currency deltas must be zero before the callback returns.

`feesAccrued` is used only for collection reporting. It is already included in core's
net caller delta and is never added to settlement a second time. A missing wallet
balance reverts with `NeedsInventory(token, available, required)`. Any failure rolls
back core positions, balances, registry, clock changes and operation state together.

Deposits check both the manager's debit and vault credit. Outgoing transfers and
core takes check both sides too. Tested short credits, extra sender debits and false
returns fail atomically. This does not certify arbitrary token behavior: the deployment
asset allowlist remains future work and P0 still uses ordinary mock ERC-20 assets.

## Evidence and limits

`contracts/test/integration/Vault.t.sol` contains 18 tests with real PoolManager,
hook, vault and escrow. It checks exact fee-growth payouts, the normal 3,000-second
and early-exit 1,200-second vectors, callback/lifecycle reentrancy, custody separation,
rollback, blocked-recipient exit and 512 randomized capital round trips. The single
range round trips allow at most one raw unit of core rounding dust per token.

For sealed recovery, a test forces core's external slot0 read to revert: unwind
still succeeds, proving that it does not depend on a fresh depth calculation.
`SelfCallingHook` is an intentionally unsafe **test-only** fixture proving that core
skips callbacks when a hook itself initiates the modification; product contracts
do not expose that path.

M4 adds the fixed strategy limits, typed active repair plans and operator role
described in [active repair](REBALANCING.md). The setup function still closes at
activation; active changes must pass the repair policy. The older `AccountingVault` fixture remains for isolated clock
tests and must never be used as a product custodian. Stateful repair invariants,
gas limits, and atomic local bootstrap are covered by M5/M8. Production asset
allowlisting and an external audit remain pending.
