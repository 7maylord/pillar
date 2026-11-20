# Pillar

Pillar is a local Uniswap v4 prototype for buying a measurable liquidity
service. A treasury escrows a fixed budget; a manager supplies its own capital;
the hook integrates the seconds in which both directional depth targets are met;
and settlement pays only for the measured service.

The metric is conservative, fee-exclusive net curve input within an immutable
local pool-price movement bound. It does **not** certify external fair value,
guarantee fills, include gas/fees, or promise manager profitability.

## What is implemented

- A seven-callback Uniswap v4 hook with bounded piecewise depth math, a
  three-position registry, and a monotonic service clock.
- Separate vault custody and escrow budget accounting, exact conservation,
  isolated claims, early termination, fee collection, and principal exit.
- Typed active repairs with nonce, deadline, tick drift, range, contribution,
  inventory, cooldown, and postcondition bounds.
- Atomic local deployment, generated ABIs, manifest verification, deterministic
  shortfall/failed-repair/successful-repair/settlement evidence.
- A persistent event indexer, read-only API, restart-aware keeper, and responsive
  wallet-enabled dashboard with direct-chain fallback.
- 132 Solidity tests (including versioned-policy, EIP-712 intent, migration,
  curator-record, follower-share and capacity checks), 118 independent reference vectors,
  an 8,192-call stateful campaign, eighteen Node tests, gas snapshots, and
  browser reconciliation tests.

Implementation evidence is indexed in
[docs/IMPLEMENTATION_STATUS.md](docs/IMPLEMENTATION_STATUS.md). See the
[security model](docs/SECURITY.md), [gas report](docs/GAS_REPORT.md),
[integration inventory](docs/INTEGRATIONS.md), and
[deterministic demo](docs/DEMO.md). External submission work is separated in the
[submission checklist](docs/SUBMISSION_CHECKLIST.md).

The [Pillar improvement roadmap](docs/PILLAR_IMPROVEMENT_ROADMAP.md) records
proposed work to demonstrate an advantage: comparative benchmarks, mandate-aware
planning, controlled recovery, and economic evidence. These improvements are not
part of the implemented milestone claims above.

## Repository layout

The Foundry project lives in `contracts/`: production contracts in
`contracts/src/`, Solidity tests in `contracts/test/`, Forge scripts in
`contracts/script/`, and the tooling scripts in `contracts/scripts/`. Pinned
Solidity dependencies stay in the repository-root `lib/` (the `contracts/`
Foundry config points at `../lib`). The application lives in `backend/` and
`frontend/`. Each is an independent pnpm project with its own `package.json`,
`pnpm-lock.yaml`, and `node_modules`; there is no root-level Node install. Shared
helpers and generated ABIs live in each app (`backend/shared`, `backend/abi`,
`frontend/shared`, `frontend/abi`). Run Forge either from `contracts/` or with
`forge --root contracts` from the root.

## Prerequisites

- Foundry 1.5.1 with Solidity 0.8.26 / Cancun support
- Node 24.15.0 and pnpm 10.25.0
- Python 3 and Git
- Medusa 1.3.1 for the `pnpm fuzz:medusa` campaign; the script provisions a
  local `crytic-compile` venv automatically
- Network access only for the first dependency install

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
pnpm fuzz:medusa
pnpm test
pnpm typecheck
pnpm build
```

`pnpm fuzz:medusa` is a local-only campaign and is not run by GitHub Actions; it
requires Medusa and provisions its own `crytic-compile` venv.

## Run the local product

Run the persistent commands in separate terminals:

```sh
pnpm dev:chain
pnpm dev:backend
pnpm dev:frontend
```

After the chain starts, use another terminal:

```sh
pnpm abi:export
pnpm deploy:local
pnpm verify:deployment
pnpm demo
pnpm test:e2e
```

Open `http://127.0.0.1:3000`. Env files are kept beside the code that uses them:
`contracts/.env.local.example`, `backend/.env.local.example` and
`frontend/.env.local.example` show the local defaults. For testnet, use
`contracts/.env.deploy.example`, `backend/.env.backend.example` and
`frontend/.env.frontend.example`. The keeper is disabled by default; if enabled, its
private key must match the manifest operator and must never use a `NEXT_PUBLIC_`
variable. Browser tests additionally require Playwright's Chrome/Chromium setup:
`pnpm test:browser`.

The local scripts reject an unexpected URL, chain ID, or non-Anvil client before
using the public Anvil mnemonic. They use mock assets only and never target a
public network.

## Submission state

M0–M8 are implemented and locally verified. M9's repository evidence, screenshot,
credits, and recording script are present. The local manifest and demo evidence are
pinned to validated source commit `664e88c`. A human still has to record/publish the
under-five-minute narrated video and provide any external submission/project IDs.
There are no claimed partner integrations or public deployments.

The complete source specification and product decisions remain in
[PILLAR_README_PRD_TRD.md](PILLAR_README_PRD_TRD.md). Dependency revisions
and hashes are recorded in `dependencies.lock.json`.
