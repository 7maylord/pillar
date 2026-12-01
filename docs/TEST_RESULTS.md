# M0 validation — 2 November 2026

This section records the original M0 working-tree validation. The release rerun and
immutable source revision are recorded at the end of this document.

## Environment

- Forge 1.5.1-stable (`b0a9dd9ceda36f63e2326ce530c10e6916f4b8a2`).
- Solidity 0.8.26, Cancun, optimizer 200 runs, no via-IR, FFI disabled.
- Python 3.14.0; bootstrap also tested using macOS `/bin/bash`.
- Dependency commits and source hashes: `dependencies.lock.json`.

## Commands and outcomes

| Command | Outcome |
| --- | --- |
| `bash -n scripts/bootstrap-deps.sh` | Pass |
| `bash contracts/scripts/bootstrap-deps.sh --dry-run` | Emits exact Forge revision arguments without installation |
| `bash contracts/scripts/bootstrap-deps.sh` | Installation completed; subsequent invocation verifies existing sources |
| `bash contracts/scripts/bootstrap-deps.sh --check` | Five direct dependency hashes and Solmate hash pass |
| `python3 scripts/test_bootstrap_deps.py` | 3 passed: offline reuse, source-change rejection/preservation, missing-dependency check without installation |
| `forge config --json` | Explicit remappings, 0.8.26 / Cancun, FFI false, fuzz 512, invariant 128 × 64 confirmed |
| `forge fmt --check` | Pass |
| `forge build --sizes` | Pass; 79-source compilation; no code-size limit override |
| `forge test -vv` | 13 passed, 0 failed, 0 skipped outside the macOS sandbox |
| `git diff --check` | Pass for tracked differences; new files remain untracked |

The integration suite covers real core initialization, all seven enabled callbacks,
liquidity additions/removals, zero-delta fee collection dispatch, exact-input swaps,
exact-output swaps in both directions, valid and invalid CREATE2 permission bits,
binding authorization, initialization hijacks, wrong PoolIds, direct callback
calls, and liquidity-caller spoofing through hookData.

Compiler metadata was inspected and asserted to contain no nested second v4-core.
The only compiled nested dependency is `lib/v4-core/lib/solmate/src/auth/Owned.sol`.
Runtime bytecode measured from artifacts: PoolManager 19,766 bytes; compatibility
hook fixture 4,265 bytes. These are not final product gas or code-size measurements.

## Failures encountered and resolved

- Archive and Forge downloads initially failed sandbox DNS. The archive escalation
  was declined; the later Forge-based installation was approved.
- `${@}` under Bash nounset failed without arguments on macOS. Using `$@` fixed
  it; the bootstrap tests exercise no-argument invocation.
- Reinstalling with `forge install --no-git` failed on nonempty directories. The
  bootstrap now verifies source hashes and skips matching installed dependencies.
- Solidity compiled in the sandbox, but Forge crashed in macOS system proxy setup.
  The same test command passed after approved execution outside the sandbox.
- Forge emitted informational named-struct-field lint notes for test fixtures and
  an Etherscan configuration warning. Compilation and tests succeeded.

## M1 validation — 2 November 2026

Toolchain and dependency pins remain unchanged. Implemented source:
`contracts/src/libraries/DepthMath.sol` and `PositionRegistry.sol`. M0 compatibility
tests remain green after parameterizing the fixture's pool fee.

| Command | Outcome |
| --- | --- |
| `python3 contracts/scripts/depth-reference.py` | Generated 118 independent Decimal/Fraction vectors, seed `0xd3e7` |
| `python3 contracts/scripts/depth-reference.py --check` | All vectors reproduce exactly; model's inward-band inequalities pass |
| `forge test --offline --fuzz-seed 0xd3e7 -vv` | 31 passed, 0 failed, 0 skipped across four suites |
| `python3 scripts/test_bootstrap_deps.py` | 3 passed |
| `bash contracts/scripts/bootstrap-deps.sh --check` | All pinned source hashes match |
| `forge build --offline --sizes` | Pass; fixture runtime sizes remain below the standard code-size limit |
| `forge fmt --check` | Pass |

Suite breakdown: 13 compatibility tests, four depth-math tests, three registry
validation tests and 11 real-core measurement tests. Three fuzz properties each
ran 512 cases (1,536 total), including 512 comparisons against actual fee-free
core swaps in both directions. All 1,000 supported basis-point multipliers are
checked for inward rounding. Independent fixture comparisons use exact equality.

Registry tests exercise the three-position cap, salt/range checks, rejected signed
and aggregate liquidity limits, partial removal, fee pokes, slot reuse and cache
consistency after swaps. Tests also demonstrate that idle tokens and trading fees
do not count as depth, and that core can cross gaps the metric intentionally excludes.

The economic example is exercised with actual mock 18/6-decimal tokens and then
6/18-decimal tokens in sorted address order. Fee tests cover LP fees alone and LP
plus protocol fees; both leave the net-input metric unchanged. T-32's eventual UI
display-conversion requirement is not covered by these M1 fixtures.

Core comparisons require zero overstatement and at most 14 raw units of difference
from core's rounded-up net input. `docs/DEPTH_MATH.md` derives this test-only bound
and distinguishes it from the exact reference checks and production eligibility.

The measurement integration artifact has 85 source files and one v4-core graph.
Current runtime sizes: CompatibilityHook 4,265 bytes; MeasurementHook 11,276 bytes;
PoolManager 19,766 bytes. Test gas totals include CREATE2 address mining and are
not product callback-gas measurements.

Failures resolved: the first measurement test deployment helper hit Solidity's
stack limit; splitting token setup from hook deployment fixed it without enabling
via-IR. Running Forge with `--offline` avoids the earlier macOS proxy-client crash;
the full M1 suite passed inside the sandbox without network access.

## M2 validation — 3 November 2026

Implemented `PillarHook.sol`, `ServiceEscrow.sol`, `ServiceAccounting.sol`, and
the narrow binding/lifecycle interfaces. The hook uses the verified M1 libraries.
The integration suite runs these contracts against real core with a test-only
position owner (`AccountingVault`); the production capital vault is not implemented.

| Command | Outcome |
| --- | --- |
| `forge test --offline --fuzz-seed 0xd3e7 -vv` | 57 passed, 0 failed, 0 skipped across six suites |
| `forge build --offline --sizes` | Pass without runtime code-size overrides |
| `forge fmt --check` | Pass |
| `python3 contracts/scripts/depth-reference.py --check` | 118 vectors reproduce exactly |
| `python3 scripts/test_bootstrap_deps.py` | 3 passed |
| `bash contracts/scripts/bootstrap-deps.sh --check` | Pinned dependency hashes match |

New suites contain 22 accounting integration tests and four accounting-unit tests.
Five fuzz properties across the complete suite ran 512 cases each (2,560 total).
The clock fuzz property exercises 16 state transitions per case, then seals and
checks that subsequent time and qualification changes cannot modify the result.

Evidence includes exact normal and early-exit payouts, same-timestamp transitions,
no-activity intervals, activation/deadline boundaries, short and extra-debit funding,
outgoing transfer tax and false-return rejection, failed-recipient isolation,
reentrant claim attempts, coincident recipients, repeated settlement/claims and
excess recovery without consuming liabilities. A real swap shortfall also reproduces
the 3,000-second vector without changing hook storage directly.

Actual hook tests reject mismatched metric/duration/pool/manager bindings, incomplete
initialization bindings, incorrect initial prices, unauthorized callers and wrong
PoolIds. Lifecycle calls attempted inside actual core unlock callbacks fail, as do
checkpoints during a vault operation. Finalization and early exit require no outgoing
token transfer; post-seal unwinds preserve accounting and disable cached measurement.

Review found that a separately deployed escrow pointing to an already-bound hook
could otherwise accept funding it could not settle. `fund()` now verifies the
hook/vault/escrow bindings before accepting tokens, with a regression test.

The accounting integration artifact has 95 source files and one core graph.
Runtime sizes: PillarHook 16,406 bytes; ServiceEscrow 8,068 bytes. No product
hot-path gas budget has been approved; test gas includes address mining.

## M3 validation — 3 November 2026

Implemented `PillarVault.sol` with no dependency or compiler changes. The new
`Vault.t.sol` suite runs the actual vault, hook and escrow against real core. The
earlier accounting fixture remains solely for isolated clock regression tests.

| Command | Outcome |
| --- | --- |
| `forge test --offline --fuzz-seed 0xd3e7 -vv` | 75 passed, 0 failed, 0 skipped across seven suites |
| `forge build --offline --sizes` | Pass; no code-size overrides |
| `forge fmt --check` | Pass |
| `python3 contracts/scripts/depth-reference.py --check` | 118 vectors reproduce exactly |
| `python3 scripts/test_bootstrap_deps.py` | 3 passed |
| `bash contracts/scripts/bootstrap-deps.sh --check` | All pinned source hashes match |

The 18 new integration tests cover all six M3 gates (T-05, T-20, T-21, T-25,
T-27, T-31). Six fuzz properties across the full suite run 512 cases each (3,072
total). The new property varies range width and liquidity through deposit, real
add, collection, unwind and full withdrawal, reconciling capital including at most
one raw unit of core rounding dust per token.

Other evidence: three-position unwind and slot reuse; exact fee payouts computed
from core fee growth without double-counting; active capital locks including the
expired-but-unfinalized interval; exact normal/early service settlement through
swaps; terminal exit with a blocked manager-payment recipient and no paid claims;
and separate budget custody when a pool asset is also the escrow payment token.

Real unlock probes reject activation, checkpoint, termination, finalization and
vault actions while core is unlocked. Token-transfer probes use the test manager's
privileges to attempt nested operations and activation during withdrawal; the vault
operation guard blocks them. A replay of the consumed payload fails even when the
test impersonates core during settlement. Transfers with short credits, extra
sender debits and false returns fail atomically; inventory failure after the first
asset has settled rolls back both currencies, positions and registry.

`SelfCallingHook` deliberately initiates real modifications and receives zero
liquidity callbacks; actual vault operations update the registry. A sealed unwind
succeeds with core's external slot0 read mocked to revert, establishing that fresh
depth calculation is not required for exit.

One test setup initially expected the vault's extra-debit check but core's token
transfer reverted earlier for insufficient balance. Adding surplus mock tokens to
core lets that transfer complete and tests the intended vault balance check. No
production relaxation was needed.

The vault integration artifact contains 98 sources with a single v4-core graph.
Runtime sizes: PillarVault 12,996 bytes, PillarHook 16,406 bytes and
ServiceEscrow 8,068 bytes. Test gas includes CREATE2 mining and is not a product
operation gas budget. No dependency installations or transaction broadcasts occurred.

## M4 validation — 3 November 2026

`PillarVault.sol` adds fixed-policy active repair, typed plans, operator control,
readiness reasons and policy identity. Constructor tick spacing is now restricted
to the PRD's P0 value of 60. No dependencies or compiler settings changed.

| Command | Outcome |
| --- | --- |
| `forge test --offline --fuzz-seed 0xd3e7 -vv` | 93 passed, 0 failed, 0 skipped across eight suites |
| `forge build --offline --sizes` | Pass; no code-size overrides |
| `forge fmt --check` | Pass |
| `python3 contracts/scripts/depth-reference.py --check` | 118 vectors reproduce exactly |
| `python3 scripts/test_bootstrap_deps.py` | 3 passed |
| `bash contracts/scripts/bootstrap-deps.sh --check` | All pinned source hashes match |

The 18 new tests in `Rebalance.t.sol` cover T-22–T-24. The complete suite has seven
fuzz properties at 512 runs each (3,584 cases). New fuzz cases execute real repairs
in both directions, prove the absolute target liquidity and final qualification,
reconcile the sum of core/vault balances and check that transient deltas are zero.

An actual operator repairs a shortfall and reproduces the exact 3,000-second payout
vector. Further tests replace three positions atomically, use removed-position
credits without idle inventory, and recover from `NeedsInventory` after a manager
top-up. Failed contribution, final-idle and qualification checks compare balances,
clock, settlement projection, registry, core positions, nonce and last-repair time
before/after. Exact wallet bounds pass; reducing a maximum or raising a minimum by
one raw unit fails. Nonce/deadline/drift/cooldown boundaries and invalid target lists
are covered, along with negative tick floor alignment and global range clamping.

The shared `VaultFixture` now hosts the unchanged real-stack deployment/probe helpers;
M3's 18 custody tests remain independent and pass. Callback replay payloads were
updated for the tagged internal operation encoding. The shared policy validator is
also exercised by a test harness at global tick bounds; that test is validation
coverage, not proof of feasible service at extreme prices.

Operator tests reject withdrawals, unwind, deposit/setup, role replacement, arbitrary
execution and service activation/termination. Fee collection stays in the vault;
rotation disables old authority and invalidates prepared plans without resetting
cooldown. Actual unlock/transfer probes cover readiness reasons, nested repair and
role changes during an operation.

The repair integration artifact contains 96 sources and a single core graph.
Runtime sizes: hook 16,406 bytes, vault 20,434 bytes, escrow 8,068 bytes. The vault
has 4,142 bytes of standard runtime-size headroom. Reported test gas is not an
approved product gas budget. No network installation or transaction broadcast occurred.

## M5–M8 validation — 4 November 2026

At the time these M5–M8 results were recorded the project used the root Foundry
layout. The Foundry project has since moved under `contracts/`; commands are now
run with `--root contracts` and pinned dependencies remain in the root `lib/`.
There is still only one dependency graph.

| Command | Outcome |
| --- | --- |
| `forge fmt --check` | Pass |
| `forge build --offline --sizes` | Pass; production artifacts below runtime/initcode limits |
| `forge test --offline --fuzz-seed 0xd3e7` | 102 passed, 0 failed, 0 skipped across 11 suites |
| invariant suite | 128 runs × 64 calls; 8,192 handler calls, zero reverts |
| `python3 contracts/scripts/depth-reference.py --check` | 118 independent vectors pass |
| `python3 scripts/test_bootstrap_deps.py` | 3 pass |
| `pnpm test` | 15 pass: math/orientation, lifecycle boundaries, recipient-correct claim reads, actionable errors, API terminal semantics, indexer reorg/interval replay, planner inventory/skip states, keeper restart/replacement |
| `pnpm typecheck` | Root/backend/frontend pass under Node 24.15.0 |
| `pnpm --dir frontend build` | Next.js 16.4.4 production build passes |
| `pnpm test:browser` | 2 pass: settled-value reconciliation and mobile layout |
| `pnpm verify:deployment` | Local manifest, bytecode, bindings, identities, and roles pass |
| `pnpm test:e2e` | Saved settlement evidence reconciles with the settled chain |

The stateful handler call counts were: advance 1,031; checkpoint 1,002; claim
1,053; collect 1,089; deposit 1,066; finalize 1,003; repair 968; swap 980.
Named invariant coverage is documented in `docs/SECURITY.md`.

Gas comparisons use a minimal hook with the same permission flags. Incremental
swap gas was 72,505 (one/steady), 71,011 (one/transition), 75,829
(three/steady), and 73,515 (three/transition), all below the 200,000 P0 budget.
Runtime sizes: hook 16,406 bytes, vault 20,434, escrow 8,068, deployer 3,437,
lens 1,343. Full snapshots are in `docs/GAS_REPORT.md`.

The deterministic Anvil run deployed the actual PoolManager stack, created a real
swap shortfall, rejected an insufficient-inventory repair simulation, executed and
receipt-reconciled the repair through the real keeper, and finalized 3,000 qualified seconds. Raw USDC amounts reconcile
to 10,000,000,000 gross, 9,500,000,000 manager, 500,000,000 platform, and
2,000,000,000 buyer refund. Evidence is in `deployments/demo-evidence.json`.
The canonical event replay derives three bounded intervals of 600 qualified,
600 below target, and 2,400 qualified seconds; Playwright asserts the visible
shortfall interval. Scenario timestamps are anchored to the contract start time.

## Release validation — 8 November 2026

Source commit `664e88c8c27ce4aacc87bf1f1d925eb3afb2016c` passed the complete README
validation sequence: dependency source verification, 118 reference vectors,
formatting, offline build, 102 Solidity tests, the dedicated 8,192-call invariant
campaign, gas snapshots, 15 Node tests, typechecking, ABI export, and the Next.js
production build. A fresh Anvil deployment then passed manifest verification, the
deterministic keeper campaign, receipt reconciliation, and both Playwright tests.
`deployments/31337.json` records that source commit; `deployments/demo-evidence.json`
records the resulting transaction hashes and exact 9,500/500/2,000 USDC split.

## Audit pass and testnet re-run, 1 December 2026

A review of the contracts and the app found and fixed: unauthenticated `attachSupport` (a stranger
could fix the follower split and enroll as the sole follower), mandate creation not bound to the
named manager (record pollution and address squatting), a zero-address follower book that broke
the dashboard between the two creation transactions, a missing add-chain fallback for wallets,
and an unverified setup-service response. Each contract fix has a regression test that fails
without it. Forge: 148 tests in 16 suites; app: 33 tests; typecheck, production build and
`pnpm test:judge` (browser wallet lifecycle) pass.

The factory was redeployed on Unichain Sepolia as `0x814badbccdffcb15431274ec1ef02c93881431cf`
(block 69,300,187, [deployment tx](https://sepolia.uniscan.xyz/tx/0x4076f43c510abdd4c9b735b910813aeb27701b0919a42d8e70cdc056c9cf5658)).
Its runtime, PoolManager and all five component approvals verify against the committed release.

`pnpm test:hook` ran the full lifecycle twice through it (mint, create, attach support, follow,
seed, activate, swap into shortfall, repair, finalize, all claims, follower yield and redeem).
Both settled 171 of 180 qualified seconds with a 600 USDC buyer refund. Simulated from a stranger
account against the live factory, `createMandateCore` and `attachSupport` both revert
`Unauthorized`, while the named manager passes the check.

| Mandate | Escrow | Transactions |
| --- | --- | --- |
| #1 | `0xE5Ba8EE18A0c7580A512906321C3dEfAF107966d` | 23 |
| #2 | `0x5306aE213d3ED418fbd4bC9C04224C71672694a6` | 23 |

## Remaining validation

CI is configured but has not run on a hosted runner. No independent audit,
mainnet-fork campaign, production asset allowlist, or
human-narrated video has been completed. Transfer tests do not certify arbitrary
ERC-20s; rebasing/callback-bearing assets remain unsupported. The local evidence is
commit-pinned but is not a public or production deployment.
