# Pillar contracts

Foundry project for the Pillar measured-liquidity protocol. Solidity `0.8.26`,
Cancun, `via_ir = true` with `optimizer_runs = 1` so the vault stays below the
EIP-170 size limit. See `../PILLAR_README_PRD_TRD.md` for the specification and
`../docs/DEPENDENCIES.md` for pinned dependency provenance.

## Layout

| Path | Responsibility |
| --- | --- |
| `src/PillarHook.sol` | Seven-callback v4 hook: depth measurement, position registry, service clock, escrow binding |
| `src/PillarVault.sol` | Manager capital, core positions, bounded rebalances, versioned policy, EIP-712 intents, migration |
| `src/ServiceEscrow.sol` | Buyer budget, settlement, isolated claims, registry/follower binding |
| `src/PillarFactory.sol` | Long-lived CREATE2 factory for unlimited mandate stacks |
| `src/PillarDeployer.sol` | Original one-shot local bootstrap (kept for the local Anvil demo) |
| `src/CuratorRegistry.sol` | Append-only per-manager epoch records |
| `src/FollowerBook.sol` | Pro-rata follower shares, service-yield distribution, registry-gated capacity |
| `src/PillarLens.sol` | Read-only pricing helper used by the planner and UI |
| `src/TestToken.sol` | Permissionless-mint mock asset for testnet beta |
| `src/LocalToken.sol` | Local Anvil mock with owner-only mint and transfer guards |
| `src/libraries/` | `DepthMath`, `PositionRegistry`, `ServiceAccounting`, `Policy` |
| `src/interfaces/` | Pillar application interfaces |
| `src/medusa/` | Self-contained Medusa fuzz harness |
| `test/`, `snapshots/` | Solidity suites and gas snapshots |
| `script/` | Forge scripts |
| `scripts/` | TS/Python tooling: local/testnet deploy, demo, ABI export, fuzzing, smoke test |

Dependencies stay in repository-root `../lib/`, resolved through `foundry.toml`
and `remappings.txt`, and restored by `scripts/bootstrap-deps.sh` from
`../dependencies.lock.json`. Do not commit `lib/`; the bootstrap verifies exact
source hashes before reusing an existing install.

## How the factory works

`PillarFactory` is the permanent entry point. `createMandate` deploys hook +
vault + escrow + registry + follower book via CREATE2 in one transaction. The
hook salt is mined off-chain so the resulting address carries the `0x2fc0`
permission bits (the seven callbacks Pillar implements). The factory pins the
chain's PoolManager and the five component creation-code hashes in its
constructor, then verifies the salt, flags, bootstrapper bindings and pool
binding on-chain before initializing the pool.

EIP-7825 caps ordinary wallet transactions at ~16.7M gas on Unichain. A
five-contract creation costs ~13.7M, which wallets may reject after adding their
own buffer. For wallet-driven flows use the staged path:

1. `createMandateCore(creationCodes[3], salts[3], key, price, terms, policy)` —
   deploys hook, vault and escrow (~11.5M gas) and initializes the pool.
2. `attachSupport(mandateId, creationCodes[2], salts[2], key, followerBps)` —
   deploys registry and follower book (~2.3M gas) and binds them to the escrow.

`MandateCreated` from stage 1 intentionally carries zero addresses for registry
and follower book; read `mandates(id)` after stage 2 to get the final stack. The
backend indexer merges `SupportAttached` events for discovery.

Current beta factory: `0xe94d5e08d9b819ff39582a0ae2a85131390026d2` on Unichain
Sepolia (chain 1301). See `../docs/TESTNET_DEPLOYMENT.md` for the receipt and
verified mandates.

## Commands

Run these from the repository root; they pass `--root contracts` automatically:

```sh
pnpm deps:bootstrap
pnpm abi:export               # regenerate both app ABIs after contract changes
pnpm contracts:fmt
pnpm contracts:build          # or forge build --root contracts --sizes
pnpm contracts:test           # 134 Solidity tests
pnpm contracts:invariants
pnpm contracts:gas            # refresh snapshots/
pnpm fuzz:medusa              # optional local Medusa campaign
```

From this directory, the equivalent raw Forge commands are:

```sh
forge build
forge fmt --check
forge test
forge test --match-path test/integration/Factory.t.sol -vv
```

CI runs from the root (`../.github/workflows/pillar.yml`).

## Tooling scripts (`scripts/`)

| Script | Purpose |
| --- | --- |
| `bootstrap-deps.sh` | Restore and verify pinned Solidity dependencies |
| `deploy-local.ts` | Deploy the one-shot stack on Anvil and write `deployments/31337.json` |
| `deploy-unichain.ts` | Deploy the original reference stack on Unichain Sepolia |
| `deploy-factory.ts` | Deploy a new long-lived factory with verified component hashes |
| `create-mandate.ts` | Submit a prebuilt staged creation payload with your key |
| `test-hook.ts` | Full public-testnet lifecycle smoke test with your own `PRIVATE_KEY` |
| `demo.ts`, `e2e.ts`, `verify-deployment.ts` | Local evidence and chain/manifest reconciliation |
| `export-abis.ts` | Write generated ABIs into both apps |
| `depth-reference.py` | Independent 118-vector Decimal/Fraction model |
| `medusa.sh` | Provision `crytic-compile` and run the fuzz campaign |
| `judge-flow.mjs` | Self-contained local Anvil + API + browser rehearsal |

## Working on the contracts

- Keep `libs = ["../lib"]` and the explicit remappings in `foundry.toml`;
  auto-detection is disabled deliberately.
- Run `pnpm abi:export` after any ABI change; backend and frontend import from
  their own `abi/index.ts` files.
- Add negative tests for new authorization paths and refresh `snapshots/` when
  gas-relevant logic changes.
- Check `forge build --sizes` after every change; `PillarVault` is close to the
  EIP-170 limit.
- Production claims must be backed by `../docs/IMPLEMENTATION_STATUS.md`;
  proposed work stays in the roadmap and production plan.

Further reading: `../docs/REBALANCING.md`, `../docs/VAULT.md`,
`../docs/SERVICE_ACCOUNTING.md`, `../docs/DEPTH_MATH.md`, `../docs/SECURITY.md`.
