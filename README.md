# Pillar

Pillar is a Uniswap v4 protocol for **measurable liquidity service**. A treasury
escrows a fixed budget; a manager supplies its own capital; the hook integrates
the seconds in which both directional depth targets are met; and settlement pays
only for the measured service.

The metric is conservative, fee-exclusive net curve input within an immutable
local pool-price movement bound. It does **not** certify external fair value,
guarantee fills, include gas/fees, or promise manager profitability.

A **long-lived `PillarFactory`** deploys a complete mandate stack (hook, vault,
escrow, curator registry and follower book) on demand. One factory deployment
serves unlimited mandates — each new mandate is a transaction, not a redeploy.
The beta factory is deployed on Unichain Sepolia at
`0x76b6a700a01949692de2ae48c4316a059959d699`.

## What is implemented

- A seven-callback v4 hook with bounded piecewise depth math, a three-position
  registry and a monotonic service clock.
- Vault custody and escrow budget accounting with exact conservation, isolated
  claims, early termination, fee collection and principal exit.
- Typed active repairs with nonce, deadline, tick drift, range, contribution,
  inventory, cooldown and postcondition bounds.
- **Curator layer:** versioned policies, EIP-712 manager-signed rebalance
  intents, timelocked policy migration with opt-out, an append-only on-chain
  curator registry, and pro-rata follower shares with service-yield
  distribution and registry-gated capacity.
- A reusable CREATE2 factory with off-chain hook-address mining verified
  on-chain; backend salt-mining API and dashboard "Create mandate" flow.
- A persistent event indexer, read-only API, restart-aware keeper, and wallet-
  enabled dashboard with direct-chain fallback.
- 134 Solidity tests, 21 Node tests, 118 reference vectors, an 8,192-call
  stateful campaign, a Medusa fuzz campaign and browser reconciliation tests.

Evidence: [implementation status](docs/IMPLEMENTATION_STATUS.md),
[security model](docs/SECURITY.md), [gas report](docs/GAS_REPORT.md),
[integration inventory](docs/INTEGRATIONS.md),
[production plan](docs/PRODUCTION_IMPLEMENTATION_PLAN.md). Caveats and remaining
audit work: [testnet readiness](docs/TESTNET_READINESS.md). The beta deployment,
factory address and verified mandate are recorded in
[testnet deployment](docs/TESTNET_DEPLOYMENT.md).

## Repository layout

- `contracts/` — Foundry project: `src/`, `test/`, `script/`, `scripts/`,
  `foundry.toml`, `remappings.txt`. Dependencies stay in root `lib/` via
  `../lib`; run Forge from `contracts/` or with `forge --root contracts`.
- `backend/` — independent pnpm app: chain reader, indexer, keeper, read API,
  typed-data builders (`strategy/intents.ts`, `strategy/mandates.ts`).
- `frontend/` — independent pnpm Next.js app: dashboard, wallet actions and
  "Create mandate" form.
- `docs/` — specification, evidence, roadmap and plans.

Each app owns its `package.json`, `pnpm-lock.yaml` and `node_modules`; there is
no root-level Node install. Env files live beside the code that uses them
(`contracts/.env.*`, `backend/.env.*`, `frontend/.env.*`), with `.example`
templates committed and real files gitignored.

## Prerequisites

- Foundry 1.5.1, Solidity 0.8.26 / Cancun
- Node 24.15.0 and pnpm 10.25.0
- Python 3, Git, Docker (optional, for the packaged stack)
- Medusa 1.3.1 for `pnpm fuzz:medusa` (local-only; provisions its own venv)
- Network access for the first dependency install

## Validate everything

```sh
pnpm --dir backend install --frozen-lockfile
pnpm --dir frontend install --frozen-lockfile
pnpm deps:bootstrap
python3 contracts/scripts/depth-reference.py --check
pnpm contracts:fmt
pnpm contracts:build
pnpm contracts:test
pnpm contracts:invariants
pnpm contracts:gas
pnpm fuzz:medusa   # optional, local only
pnpm test
pnpm typecheck
pnpm build
```

## Local demo (Anvil, chain 31337)

```sh
pnpm dev:chain                 # terminal 1
pnpm dev:backend               # terminal 2
pnpm dev:frontend              # terminal 3
pnpm abi:export
pnpm deploy:local
pnpm verify:deployment
pnpm demo
pnpm test:e2e
```

Open `http://127.0.0.1:3000`. Local scripts reject unexpected URLs, chain IDs or
non-Anvil clients before using public Anvil keys. Browser tests require
Playwright's Chrome/Chromium (`pnpm test:browser`).

## Testnet beta (Unichain Sepolia, chain 1301)

Copy the templates and fill in `PRIVATE_KEY` in `contracts/.env.deploy`:

```sh
cp contracts/.env.deploy.example contracts/.env.deploy
cp backend/.env.backend.example backend/.env.backend
cp frontend/.env.frontend.example frontend/.env.frontend
```

Optional one-time steps to deploy the factory and create a mandate:

```sh
pnpm deploy:factory
# POST /factory/build with mandate parameters, then:
pnpm create:mandate
```

The running stack is documented in
[docs/TESTNET_DEPLOYMENT.md](docs/TESTNET_DEPLOYMENT.md). The Docker packaging
(`Dockerfile.backend`, `Dockerfile.frontend`, `docker-compose.yml`) builds both
services; `docker compose up -d` runs the integrated beta stack. A plain-pnpm
local run against testnet also works — point `NEXT_PUBLIC_READ_API_URL` at the
active backend port and set `FACTORY_ADDRESS` / `INDEXER_START_BLOCK` as needed.

**Beta limits:** mock assets with permissionless mint, no independent audit, no
asset allowlist or price oracle. Not suitable for real funds.

## Production status

The core prototype and curator layer are locally verified and beta-deployed.
Remaining production work is in
[docs/PRODUCTION_IMPLEMENTATION_PLAN.md](docs/PRODUCTION_IMPLEMENTATION_PLAN.md):
independent security review/fork rehearsal, expanded invariant coverage and
benchmark reconciliation. No audit or production claim is made.

The original specification is [PILLAR_README_PRD_TRD.md](PILLAR_README_PRD_TRD.md);
dependency revisions and hashes are in `dependencies.lock.json`.
