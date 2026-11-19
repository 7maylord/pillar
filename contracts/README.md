# Pillar contracts

Foundry project for the Pillar measured-liquidity service. Pinned to Solidity
`0.8.26` to match the vendored v4-core. See `../PILLAR_README_PRD_TRD.md` for the
specification and `../docs/DEPENDENCIES.md` for pins and provenance.

## Layout

| Path | Responsibility |
| --- | --- |
| `src/PillarHook.sol` | Depth measurement, position registry, service clock and escrow binding |
| `src/PillarVault.sol` | Manager capital, core positions, typed rebalance plans and fee collection |
| `src/ServiceEscrow.sol` | Buyer budget, settlement and early termination |
| `src/PillarDeployer.sol` | Atomic hook/vault/escrow bootstrap |
| `src/PillarLens.sol` | Read-only pricing helper for the backend and dashboard |
| `src/libraries/` | Depth math, position registry and service accounting |
| `src/interfaces/` | Pillar application interfaces |
| `test/` | Unit, integration, invariant and gas suites |
| `script/`, `scripts/` | Forge deployment script and TS/Python tooling |
| `snapshots/` | Gas snapshots |

Pinned Solidity dependencies stay in the repository-root `../lib/` directory;
`foundry.toml` and `remappings.txt` resolve them through `../lib`.

## Commands

From this directory:

```shell
forge build
forge fmt --check
forge test
```

From the repository root, use `forge --root contracts`, for example
`forge test --root contracts --offline --fuzz-seed 0xd3e7`, or the `pnpm
contracts:*` scripts. CI runs from the root; see `.github/workflows/pillar.yml`.
