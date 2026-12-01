# Integration inventory and credits

| Component | Exact version | Code path | Exercised evidence |
| --- | --- | --- | --- |
| Uniswap v4 core | `d153b048868a60c2403a3ef5b2301bb247884d46` | `lib/v4-core`, `contracts/src/`, `contracts/test/integration` | Real PoolManager callbacks, swaps, liquidity, invariants, and local demo |
| Uniswap v4 periphery | `7ebd04b161745b75ed0c24ba2df3bc7c25f65606` | `lib/v4-periphery`, deployment/test routers | Address mining and real local pool operations |
| Uniswap hooks | `bd5287c4a9f5c22c2393f7587a9b357662916115` | `lib/uniswap-hooks` | Hook scaffolding compiled in the single root graph |
| OpenZeppelin Contracts | `fcbae5394ae8ad52d8e580a3477db99814b9d565` | `lib/openzeppelin-contracts`, `contracts/src/` | Transfer safety, reentrancy, and math/cast tests |
| forge-std | `a6d71da563bbb8d6eef8fbec3a16c61c603d2764` | `lib/forge-std`, `contracts/test/` | 102 Solidity tests, fuzzing, invariants, and gas snapshots |
| Viem | `2.57.16` | `contracts/scripts/`, `frontend/` | Deployment, reads, wallets, keeper simulation/broadcast, E2E |
| Next.js / React | `16.4.4` / `19.3.1` | `frontend/` | Production build, `/api` route handlers and desktop/mobile Playwright checks |
| Node.js | `24.15.0` | `frontend/src/server/indexer.ts`, `frontend/src/server/keeper.ts` | Range-splitting log reads, pruned-history reporting and pending-nonce keeper tests |

There are **no partner, sponsor, oracle, hosted indexing, wallet-brand, or
third-party automation integrations** in this prototype. The assets are local
mocks and all demo transactions run on Anvil chain 31337. Reactive and external
price feeds appear only as future research in the PRD and are not submission
claims.

Exact source revisions and hashes are recorded in `dependencies.lock.json`; exact
JavaScript packages are locked in `frontend/pnpm-lock.yaml`, installed into
`frontend/node_modules`.
Generated ABIs and the factory release in `frontend/abi/` come from
this repository's compiled artifacts. Original Pillar application code, depth model, accounting, keeper,
API, and interface are in this repository; upstream license notices remain in
their dependency directories.
