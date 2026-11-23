# Pillar

**Measured, curated liquidity — native to Uniswap v4.**

A treasury funds a mandate: *"keep two-sided depth available within a bounded
local price move."* A manager commits capital and rebalances it. Pillar's hook
measures whether the mandate was actually met, second by second, and the escrow
pays **only for the qualified time**. Managers build a verifiable on-chain
record; followers can back them pro rata and share the service yield.

The hook is not a bot wrapper: it is a rule-enforcing meter inside the pool, and
the whole system is deployed by one permanent factory — each new mandate is a
transaction, not a redeploy.

> **Live beta (Unichain Sepolia, chain 1301):** factory
> [`0x76b6a700a01949692de2ae48c4316a059959d699`](https://sepolia.uniscan.xyz/address/0x76b6a700a01949692de2ae48c4316a059959d699),
> with Mandate #1 created through it. See [the deployment record](docs/TESTNET_DEPLOYMENT.md).

---

## The problem Pillar attacks

The UHI11 brief names five open problems. Pillar's answer to each:

| Open problem | Pillar's answer |
| --- | --- |
| Passive LPs drift out of range and stop earning | A bounded repair path with typed plans, cooldown and postconditions keeps depth live; the hook measures the result |
| ALMs wrap Uniswap externally, adding trust and gas | Positions live in a vault that owns its own v4 positions; the hook enforces rules inside the pool callbacks |
| No on-chain way to verify a manager's record | `CuratorRegistry` stores append-only per-epoch qualified seconds, repairs, fees and policy version |
| Keeper rebalances are front-runnable and costly | EIP-712 manager-signed intents: the keeper/relayer carries a signed plan it cannot alter; bounds are checked on-chain |
| Curator economics are bespoke per vault | A standard mandate stack (escrow + policy + registry + follower shares) created by one factory |

**Win condition from the brief — automation + accountability + LP exit rights —
is exactly the shape of the system:** automated bounded rebalancing, verifiable
service records, and exits through escrow claims / transferable shares.

## What the hook actually does

| Callback | Behaviour |
| --- | --- |
| `beforeInitialize` / `afterInitialize` | Binds the pool identity to the mandate |
| `before/afterAddLiquidity`, `before/afterRemoveLiquidity` | Keeps a three-position registry in sync; only the vault can move core positions |
| `beforeSwap` | Authenticates the pool and checkpoints the service clock |
| `afterSwap` | Refreshes depth from real core state and marks the mandate qualified / unqualified |

The metric is conservative: fee-exclusive net curve input in both directions
before local price moves beyond an immutable bound. It is **not** external fair
value — Pillar never claims to guarantee fills, include gas, or promise profit.

## The full product, end to end

1. **Factory deploys a mandate.** `PillarFactory.createMandate` CREATE2-deploys
   hook + vault + escrow + curator registry + follower book in one transaction.
   The hook address is mined off-chain so its low 14 bits are exactly `0x2fc0`
   (the seven callbacks above); the factory verifies the salt, flags and bindings
   on-chain before initializing the pool.
2. **Buyer funds the escrow** with a fixed budget; the manager activates.
3. **Manager commits capital** to the vault and sets a range. Rebalances are typed
   plans bounded by a versioned `Policy` (tick shift, fraction moved, widths,
   idle bounds, cooldown, approved pool, postconditions).
4. **Swaps happen.** The hook measures depth and the clock accrues only qualified
   seconds. Shortfalls stop payment — and a missing service interval cannot be
   faked by a refund.
5. **Settlement** pays the manager from measured qualified time, the platform its
   fee, and refunds the buyer for undelivered time. Claims are isolated.
6. **Followers** buy pro-rata shares in the follower book and receive a cut of the
   service payment (registry-gated capacity grows with verified performance).
7. **Curator record** is written on-chain at settlement and surfaced in the
   dashboard, so the next buyer can decide whom to fund.

## Implemented features

### Core service

- Seven-callback v4 hook with bounded piecewise `DepthMath`, position registry
  and monotonic `ServiceAccounting` clock
- Vault custody with real v4 positions, exact transfer/conservation checks,
  reentrancy and unlock guards, principal exit and terminal-state recovery
- `ServiceEscrow`: funding, activation, early termination, preview settlement,
  isolated claims and refunds
- Atomic CREATE2 deployment with deterministic ABIs and manifest verification

### Curator layer (the UHI11 white-space twist)

| Feature | What it gives you | Status |
| --- | --- | --- |
| Versioned `Policy` config | Explicit, inspectable authority: max tick shift, max fraction moved per epoch, approved pool | Implemented |
| EIP-712 signed intents | Manager signs a plan; anyone can deliver it; bounds still enforced on-chain — no trusted keeper | Implemented |
| Timelocked migration + opt-out | Upgrade the *policy*, not the code; manager or depositor can exit during the window | Implemented |
| On-chain curator registry | Append-only epoch records: qualified seconds, repairs, realised fees, policy version | Implemented |
| Follower shares | Pro-rata shares, service-yield distribution, registry-gated capacity, fair-value redemption after settlement | Implemented (partial twist) |
| Consent-filtered following | Followers sign personal limits for each rebalance | Designed; not built (follower assets are not deployed in rebalances today) |

### Automation and tooling

- Restart-aware keeper, persistent SQLite indexer, read-only Fastify API,
  headless reconciled demo, and a Next.js dashboard with direct-chain fallback
- Off-chain salt mining exposed through `POST /factory/build`; `GET /factory`
  discovers every mandate from indexed `MandateCreated` events
- Medusa fuzz harness with shared Forge state machine; CI runs the full Forge,
  Node, typecheck and build suite from the repository root

### Honest boundaries

No dynamic fees, no custom curve, no proxy/upgradable implementation — the pool
keeps the standard constant-product curve and a static 0.3% fee, and contract
code is immutable. No external price oracle, asset allowlist, independent audit
or comparative benchmark results yet. Followers currently share service yield;
they do **not** yet mirror each rebalance. See
[testnet readiness](docs/TESTNET_READINESS.md) and
[security](docs/SECURITY.md).

## Why a judge should care

- **Not another generic rebalancer.** The hook meters a *paid service* and ties
  revenue to verified delivery; refunds are a consequence, not the product.
- **Fills white space.** Signed-intent rebalancing, bounded curator permissions,
  an on-chain track record and version migration are four of the brief's four
  zero-match ideas; follow-the-manager shares are lightly explored.
- **One permanent address.** The factory means no redeploy per mandate, no key
  rotation, and a stable integration point — the practical shape of a long-term
  protocol rather than a one-off demo.
- **Runs where it counts.** Contracts, backend, frontend and factory-created
  mandates are verified on a public testnet, not only in a local fixture.
- **Measured claims.** 134 Solidity tests, 21 backend tests, a Medusa campaign,
  118 reference vectors, browser E2E, and published evidence docs. Roadmap items
  are labelled proposed, never presented as shipped.

## Repository layout

- `contracts/` — Foundry project (`src/`, `test/`, `script/`, `scripts/`,
  `foundry.toml`, `remappings.txt`). Dependencies stay in root `lib/` via
  `../lib`; run Forge from `contracts/` or `forge --root contracts`.
- `backend/` — independent pnpm app: chain reader, indexer, keeper, read API,
  EIP-712 typed-data builders and CREATE2 mandate builder.
- `frontend/` — independent pnpm Next.js app: dashboard, wallet controls,
  leaderboard, follower book and "Create mandate" form.
- `docs/` — specification, evidence, roadmap and plans. Env files live beside
  the code that uses them; real env files are gitignored.

## Prerequisites and verification

Foundry 1.5.1 / Solidity 0.8.26, Node 24.15.0, pnpm 10.25.0, Python 3. Medusa
1.3.1 for the optional local fuzz campaign; Docker for the packaged stack.

```sh
pnpm --dir backend install --frozen-lockfile
pnpm --dir frontend install --frozen-lockfile
pnpm deps:bootstrap
pnpm contracts:fmt && pnpm contracts:build && pnpm contracts:test
pnpm contracts:invariants && pnpm contracts:gas
pnpm test && pnpm typecheck && pnpm build
pnpm fuzz:medusa   # optional, local only
```

## Run it

**Local (Anvil, 31337):** `pnpm dev:chain`, `pnpm dev:backend`, `pnpm dev:frontend`,
then `pnpm abi:export && pnpm deploy:local && pnpm demo && pnpm test:e2e`. Open
`http://127.0.0.1:3000`.

**Testnet beta:** copy `contracts/.env.deploy.example`,
`backend/.env.backend.example`, `frontend/.env.frontend.example` to their local
counterparts and set a funded `PRIVATE_KEY`. Then optionally
`pnpm deploy:factory` and, with parameters built by `POST /factory/build`,
`pnpm create:mandate`. Docker users can run `docker compose up -d`. Details in
[docs/TESTNET_DEPLOYMENT.md](docs/TESTNET_DEPLOYMENT.md).

## Documentation map

- [Implementation status](docs/IMPLEMENTATION_STATUS.md) — milestone-by-milestone evidence
- [Improvement roadmap](docs/PILLAR_IMPROVEMENT_ROADMAP.md) — claims, criticisms, white-space features and what remains proposed
- [Production implementation plan](docs/PRODUCTION_IMPLEMENTATION_PLAN.md) — architecture and release gates
- [Testnet readiness](docs/TESTNET_READINESS.md) / [deployment](docs/TESTNET_DEPLOYMENT.md)
- [Security](docs/SECURITY.md), [gas report](docs/GAS_REPORT.md),
  [dependency baseline](docs/DEPENDENCIES.md), [deterministic demo](docs/DEMO.md)
- Original specification: [PILLAR_README_PRD_TRD.md](PILLAR_README_PRD_TRD.md)
