# Deterministic local demo

Prerequisites: Foundry 1.5.1, Node 24.15.0, pnpm 10.25.0, Python 3, and the exact
pinned dependencies. Use separate terminals for the persistent chain, backend,
and frontend processes.

```sh
pnpm --dir backend install --frozen-lockfile
pnpm --dir frontend install --frozen-lockfile
pnpm deps:bootstrap
pnpm contracts:build
pnpm abi:export
pnpm dev:chain
```

With Anvil running, deploy and verify the stack:

```sh
pnpm deploy:local
pnpm verify:deployment
pnpm demo
pnpm test:e2e
```

Then start the read service and dashboard in separate terminals:

```sh
cp .env.example .env
pnpm dev:backend
pnpm dev:frontend
```

Open `http://127.0.0.1:3000`. The deployer refuses non-loopback RPC URLs,
non-31337 chains, and clients that do not identify as Anvil before it derives the
well-known local test accounts.

The demo deploys a real PoolManager, mock WETH/USDC, the mined seven-flag hook,
vault, escrow, lens, and router. It seeds qualifying liquidity and funds the
12,000 USDC mandate. A real swap creates 600 seconds of shortfall; an oversized
repair simulation is rejected; `Keeper.cycle()` plans, simulates, persists,
broadcasts, and receipt-reconciles the configured operator's real bounded repair;
and finalization records exactly 3,000 qualified seconds. The result is
10,000 USDC gross earned, 9,500 manager payment, 500 platform fee, and 2,000 buyer
refund. Transaction hashes and raw amounts are saved in
`deployments/demo-evidence.json`, including `repairExecutor: "keeper"` and the
reconciled keeper status; addresses and source/dependency identity are in
`deployments/31337.json`.

Scenario timestamps are anchored to the hook's onchain activation time: the swap,
repair, and contractual end occur at +600, +1,200, and +3,600 seconds. This avoids
wall-clock drift without modifying contract storage. The indexed timeline derives
600 qualified, 600 below-target, and 2,400 qualified seconds from canonical logs.

`pnpm demo` mutates the current local chain and is designed for one fresh
deployment. Restart Anvil and rerun `deploy:local` before replaying it.
