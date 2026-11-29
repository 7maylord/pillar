# Pillar contracts

Foundry project for the Pillar measured-liquidity protocol. Solidity `0.8.26`,
`via_ir` with `optimizer_runs = 1` to stay within EIP-170. See
`../PILLAR_README_PRD_TRD.md` for the specification and `../docs/DEPENDENCIES.md`
for dependency pins.

## Layout

| Path | Responsibility |
| --- | --- |
| `src/PillarHook.sol` | Depth measurement, position registry, service clock, escrow binding |
| `src/PillarVault.sol` | Manager capital, core positions, bounded rebalances, versioned policy, EIP-712 intents, migration |
| `src/ServiceEscrow.sol` | Buyer budget, settlement, claims, registry/follower binding |
| `src/PillarFactory.sol` | Long-lived CREATE2 factory: unlimited mandate stacks, mined hook addresses, on-chain verification |
| `src/PillarDeployer.sol` | Original one-shot local bootstrap (kept for the local demo) |
| `src/CuratorRegistry.sol` | Append-only per-manager epoch records |
| `src/FollowerBook.sol` | Pro-rata follower shares, service-yield distribution, registry-gated capacity |
| `src/PillarLens.sol` | Read-only pricing helper |
| `src/TestToken.sol` | Permissionless-mint mock asset for testnet beta (local demo uses `LocalToken`) |
| `src/libraries/` | Depth math, position registry, service accounting, `Policy` |
| `src/interfaces/` | Application interfaces |
| `src/medusa/` | Self-contained Medusa fuzz harness |
| `test/`, `snapshots/` | Solidity suites and gas snapshots |
| `script/` | Forge scripts |
| `scripts/` | TS/Python tooling: deploy, demo, ABI export, Medusa runner |

Dependencies stay in root `../lib/`, resolved via `foundry.toml` / `remappings.txt`
and restored by `../contracts/scripts/bootstrap-deps.sh`.

## Factory model

`PillarFactory.createMandate` deploys hook + vault + escrow + registry + follower
book via CREATE2 in one transaction. The hook salt is mined off-chain so the
address carries the `0x2fc0` permission flags; the factory verifies the salt,
flags, bootstrapper bindings and pool binding on-chain before initializing the
pool. `createMandateCore` and `attachSupport` split the stack across two
transactions so wallets on EIP-7825 chains do not reject the gas limit. See
`../docs/TESTNET_DEPLOYMENT.md` for the live beta factory
(`0xe94d5e08d9b819ff39582a0ae2a85131390026d2`) and verified mandates.

## Commands

From this directory:

```shell
forge build
forge fmt --check
forge test
forge test --match-path test/integration/Factory.t.sol -vv
```

From the repository root, use `forge --root contracts` or the `pnpm contracts:*`
scripts. CI runs from the root (`../.github/workflows/pillar.yml`). `pnpm
fuzz:medusa` runs the local Medusa campaign; `pnpm deploy:factory` and
`pnpm create:mandate` deploy and use the factory on the configured chain.
