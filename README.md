# DepthPact

DepthPact is a local Uniswap v4 prototype for buying a measurable liquidity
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
- 102 Solidity tests, 118 independent reference vectors, an 8,192-call stateful
  campaign, fifteen Node tests, gas snapshots, and browser reconciliation tests.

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

This is one root Foundry project: production contracts are in `src/`, Solidity
tests in `test/`, scripts in `script/`, and pinned Solidity dependencies in
`lib/`. The application lives in `backend/`, `frontend/`, and `packages/`. There
is no nested `contracts/` project.

## Prerequisites

- Foundry 1.5.1 with Solidity 0.8.26 / Cancun support
- Node 24.15.0 and pnpm 10.25.0
- Python 3 and Git
- Network access only for the first dependency install

## Validate everything

```sh
pnpm install --frozen-lockfile
pnpm deps:bootstrap
python3 scripts/depth-reference.py --check
forge fmt --check
pnpm contracts:build
pnpm contracts:test
pnpm contracts:invariants
pnpm contracts:gas
pnpm test
pnpm typecheck
pnpm build
```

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

Open `http://127.0.0.1:3000`. Copy `.env.example` to `.env` to customize local
ports or enable the keeper. The keeper is disabled by default; if enabled, its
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
[DEPTHPACT_README_PRD_TRD.md](DEPTHPACT_README_PRD_TRD.md). Dependency revisions
and hashes are recorded in `dependencies.lock.json`.
