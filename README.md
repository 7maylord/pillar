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

> **Live beta on Unichain Sepolia (chain 1301).** Create new mandates through
> [factory `0x814badbccdffcb15431274ec1ef02c93881431cf`](https://sepolia.uniscan.xyz/address/0x814badbccdffcb15431274ec1ef02c93881431cf).
> [Deployment receipt](https://sepolia.uniscan.xyz/tx/0x4076f43c510abdd4c9b735b910813aeb27701b0919a42d8e70cdc056c9cf5658)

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
   (the seven callbacks above). The current factory pins the five component code hashes and
   the chain’s PoolManager at deployment, verifies every component, and constructs its bindings
   on chain.
2. **Buyer funds the escrow** with a fixed budget; the manager activates.
3. **Manager commits capital** to the vault and sets a range. Rebalances are typed
   plans bounded by a versioned `Policy` (tick shift, fraction moved, widths,
   idle bounds, cooldown, approved pool, postconditions).
4. **Swaps happen.** The hook measures depth and the clock accrues only qualified
   seconds. Shortfalls stop payment — and a missing service interval cannot be
   faked by a refund.
5. **Settlement** pays the manager from measured qualified time, the platform its
   fee, and refunds the buyer for undelivered time. Claims are isolated.
6. **Followers** enroll before activation with the mandate's payment token. A
   manager can commit up to 10% of their after-platform service payment to
   followers. The book holds follower principal separately from the LP vault.
7. **Curator record** is written on-chain at settlement and surfaced in the
   dashboard, so the next buyer can decide whom to fund.

## Why would a manager share the fee?

Imagine a curator bidding for a treasury's next liquidity mandate. The curator
offers prospective customers a way to follow one job from start to finish:
commit USDC before the service starts, watch the same depth clock as the buyer,
and receive a share of whatever the curator delivers. Enrollment closes at
activation, so the total committed before service is publicly observable;
individual shares can still change hands. Followers give up the use of that
capital during the job. A missed interval cuts both payouts. For the curator,
this is a customer-acquisition expense with a
known ceiling, payable only out of earned revenue. The commercial bet is that
some of those observers later bring a mandate. A pilot should track repeat
buyers and new mandates against the rewards paid. Wallet counts alone cannot
establish independent demand. In the example below, the manager spends 950
USDC on that experiment. It pays off commercially only if the additional
business it brings earns more than 950 USDC in contribution margin. A manager
with an established customer base can set the follower split to zero.

**Where the money comes from.** In the local repair test, a treasury budgets
12,000 mock USDC for an hour. After a ten-minute shortfall, 10,000 is earned
and the buyer claims 2,000 back. The platform receives 500 (5% of earned
revenue). The manager has committed 10% of the remaining 9,500 to followers,
so the manager takes 8,550. Two holders with 60% and 40% of the shares receive
570 and 380 respectively. They separately redeem their full 6,000 and 4,000
USDC deposits. [Executable payout example](contracts/test/integration/Rebalance.t.sol).

The manager supplies the LP inventory and can also collect its pool trading
fees. Profit depends on inventory performance and execution costs. Followers
bear the opportunity cost of locking their payment tokens and contract risk.
Their payout comes entirely from the treasury's earned service payment. Zero
earned service produces zero service revenue for all three recipients. The
buyer receives the undelivered budget back.

The revised follower book issues one share per raw payment-token unit, permits
share transfers through active service, and fixes reward ownership at terminal
settlement. Principal can be withdrawn before activation or after settlement.
With no eligible shares, the unused follower allocation can be returned to the
manager. The same applies to rounding dust once every holder is accounted for.
The current Sepolia factory enforces this follower book's creation-code hash.
Mandates issued by the earlier beta factory retain their original accounting.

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
| Follower shares | Single-asset enrollment, fixed pro-rata service rewards, exact principal redemption | Implemented in source |
| Consent-filtered following | Followers sign personal limits for each rebalance | Designed; not built (follower assets are not deployed in rebalances today) |

### Automation and tooling

- Cron-driven keeper, stateless log reader and read API served as Next.js route
  handlers, headless reconciled demo, and a dashboard with direct-chain fallback
- Off-chain salt mining exposed through `POST /factory/build`; `GET /factory`
  discovers every mandate from indexed `MandateCreated` events
- Medusa fuzz harness with shared Forge state machine; CI runs the full Forge,
  Node, typecheck and build suite from the repository root

### Honest boundaries

No dynamic fees, no custom curve, no proxy/upgradable implementation — the pool
keeps the standard constant-product curve and a static 0.3% fee, and contract
code is immutable. No external price oracle, asset allowlist, independent audit
or comparative benchmark results yet. Followers currently share service yield;
they do **not** yet mirror each rebalance.

## Why a judge should care

- **Not another generic rebalancer.** The hook meters a *paid service* and ties
  revenue to verified delivery; refunds are a consequence, not the product.
- **Fills white space.** Signed-intent rebalancing, bounded curator permissions,
  an on-chain track record and version migration are four of the brief's four
  zero-match ideas; follow-the-manager shares are lightly explored.
- **One permanent address.** The factory means no redeploy per mandate, no key
  rotation, and a stable integration point — the practical shape of a long-term
  protocol rather than a one-off demo.
- **Runs where it counts.** Contracts, the Next.js app (UI and API) and factory-created
  mandates are verified on a public testnet, not only in a local fixture.
- **Measured claims.** 148 Solidity tests, 33 app tests, a Medusa campaign,
  118 reference vectors, browser E2E, and published evidence docs. Roadmap items
  are labelled proposed, never presented as shipped.

## Repository layout

- `contracts/` — Foundry project (`src/`, `test/`, `script/`, `scripts/`,
  `foundry.toml`, `remappings.txt`). Dependencies stay in root `lib/` via
  `../lib`; run Forge from `contracts/` or `forge --root contracts`.
- `frontend/` — the single pnpm Next.js app, deployable to Vercel as is. UI:
  dashboard, wallet controls, leaderboard, follower book and "Create mandate"
  form. Server (`src/server/`, exposed under `/api`): chain reader, log
  indexer, keeper, EIP-712 typed-data builders and CREATE2 mandate builder.
- Env files live beside the code that uses them; real env files are gitignored.

## Reproduce from a fresh clone

Prerequisites: Foundry 1.5.1 / Solidity 0.8.26, Node 24.15.0, pnpm 10.25.0
(`corepack enable`), Python 3, Git, Anvil. Medusa 1.3.1 is optional for fuzzing.
There is intentionally **no root `node_modules`** — `frontend/` owns the install.

1. **Clone and install.** The Foundry dependencies are restored from
   pinned revisions by the bootstrap script, not committed as submodules.

   ```sh
   git clone <repo-url> pillar && cd pillar
   pnpm --dir frontend install --frozen-lockfile
   pnpm deps:bootstrap
   pnpm abi:export
   ```

2. **Verify the whole build.**

   ```sh
   pnpm contracts:fmt && pnpm contracts:build && pnpm contracts:test
   pnpm contracts:invariants && pnpm contracts:gas
   pnpm test && pnpm typecheck && pnpm build
   pnpm fuzz:medusa   # optional, local only; provisions crytic-compile itself
   pnpm test:judge    # optional: builds an isolated local Anvil + web stack
   ```

   Expected: 148 Solidity tests, 33 Node tests, 118 depth vectors, an 8,192-call
   invariant campaign, a Medusa campaign and Playwright flow all green. CI runs
   the same checks from `.github/workflows/pillar.yml`.

3. **Run the local demo.** Two terminals:

   ```sh
   pnpm dev:chain       # Anvil, chain 31337
   pnpm dev:frontend    # Next.js (UI + /api), port 3000
   ```

   Then, in a third terminal:

   ```sh
   pnpm abi:export && pnpm deploy:local && pnpm verify:deployment
   pnpm demo && pnpm test:e2e && pnpm test:browser   # browser needs Playwright Chrome
   ```

   Open `http://127.0.0.1:3000`. The local manifest is written to
   `deployments/31337.json` and copied to `frontend/public/deployment.json`.

4. **Run against the public testnet.** Copy the two `.example` env files next
   to their code (`contracts/.env`, `frontend/.env`) and set a funded testnet `PRIVATE_KEY`. Then:

   ```sh
   pnpm deploy:factory      # optional: the pinned factory is already deployed
   pnpm dev:frontend        # loads frontend/.env automatically
   ```

   Open the dashboard, connect a wallet on Unichain Sepolia, and create a
   mandate. `FACTORY_ADDRESS` defaults to the deployed factory in
   `deployments/factory-1301.json`. Public RPCs prune `eth_getLogs`
   history, so set `RPC_HTTP_URL` to a provider with full log history (or set
   `INDEXER_START_BLOCK`); the API reports any gap as `historyPrunedThrough`.
   Keep `KEEPER_ENABLED=false` for a manual walkthrough — the UI signs each
   action.

5. **Smoke-test the hook without the UI.**

   ```sh
   PRIVATE_KEY=0x... pnpm test:hook
   ```

   The script walks the whole lifecycle with your key and writes
   `data/tester-1301-<id>.json`.

## Two-wallet and follower walkthrough (Unichain Sepolia)

For a real fee-paying run with a manager, a buyer and followers. Each signing
wallet needs testnet ETH for gas. A separate buyer or follower can open the same
landing page to mint their own mock USDC.

1. **Mint.** Open the landing page, connect the manager wallet and mint mock USDC
   and mock WETH.
2. **Create the mandate.** Select **Create mandate** and choose the service
   budget, buyer and duration. The frontend estimates the exact factory call,
   checks the chain limit and simulates at that gas before asking for a
   signature. The confirmed creation receipt opens the new escrow; share that
   mandate URL with the other wallets.
3. **Fund and enroll.** On the mandate page the buyer approves and funds the
   budget. Enroll any followers before activation. For the default 1:1 demo the
   manager deposits 1,000 of each asset, places the initial range and activates
   the three-minute window.
4. **Create a shortfall, then repair.** Approve the mock swap, move the price
   below the range and allow some shortfall time. Use **Repair liquidity** while
   the mandate is active and check that depth qualifies again.
5. **Settle.** After expiry, finalize and claim the buyer refund. Claim the
   manager and platform earnings and redeem each follower's principal and yield.
   Use real block time on Sepolia and inspect the confirmed transactions on
   Uniscan.

## Deploy to Vercel

Import the repository with **Root Directory = `frontend`**. The UI and `/api` routes
deploy together; nothing else needs hosting. Set the variables from
`frontend/.env.example` (at least `NEXT_PUBLIC_CHAIN_ID`,
`NEXT_PUBLIC_RPC_HTTP_URL`, and a full-history `RPC_HTTP_URL`).

- The app is stateless. It reads the chain directly and each warm instance caches
  its log scans; there is no database to provision.
- Log scans need an RPC with a wide `eth_getLogs` range. Free Alchemy caps it at 10
  blocks, which cannot scan the chain; set `LOGS_RPC_HTTP_URL` to a provider with a
  wide range (publicnode allows 50,000 blocks but keeps ~15 hours of history) or
  upgrade the main RPC. Contract reads work on any RPC.
- The factory release (`frontend/abi/release.ts`) and Unichain Sepolia deployment
  records (`frontend/deployments/`) are committed, so the build needs no Foundry
  output. After a contract change run `pnpm abi:export` and commit the result.
- The keeper is optional (`KEEPER_ENABLED`). It runs when something calls
  `GET /api/cron/keeper`. Use [cron-job.org](https://cron-job.org): create a job with
  URL `https://<your-app>/api/cron/keeper`, schedule every 1 minute, method GET, and
  a request header `Authorization: Bearer <CRON_SECRET>`. Set `KEEPER_ENABLED=true`,
  `KEEPER_PRIVATE_KEY` and `CRON_SECRET` in Vercel first; without the matching header
  the route returns 401.

## Command reference

| Command | What it does |
| --- | --- |
| `pnpm contracts:fmt / build / test / invariants / gas` | Forge checks from the root (`--root contracts`) |
| `pnpm test / typecheck / build` | App tests, typecheck and production build |
| `pnpm abi:export` | Regenerates `frontend/abi/` (ABIs and the factory release) and bundled deployment records from Solidity artifacts |
| `pnpm deps:bootstrap` | Restores pinned Solidity libraries into `lib/` and verifies source hashes |
| `pnpm dev:chain / dev:frontend` | Local chain and the Next.js app |
| `pnpm deploy:local / demo / verify:deployment / test:e2e` | Local Anvil lifecycle |
| `pnpm test:judge` | Self-contained local browser rehearsal with receipts |
| `pnpm deploy:factory / create:mandate` | Deploy a new factory / create a mandate on the configured chain |
| `pnpm test:hook` | Full public-testnet smoke test with your own `PRIVATE_KEY` |
| `pnpm fuzz:medusa / test:browser` | Optional local fuzz campaign / Playwright checks |

Run `pnpm abi:export` after any contract change; the app's ABIs and factory
release must match the compiled build. Env files live beside the code that uses them
(`contracts/.env.*`, `frontend/.env.*`); real files are
gitignored.
