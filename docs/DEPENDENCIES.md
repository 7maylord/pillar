# Dependency baseline

Pillar's Foundry project lives in `contracts/`. Product contracts are in
`contracts/src/`, tests in `contracts/test/`, artifacts in `contracts/out/`, and
pinned dependencies remain in the repository-root `lib/` directory; the
`contracts/foundry.toml` config resolves them through `../lib`. The original
Counter starter and unrelated `v4-hooks-public` checkout are preserved.

`dependencies.lock.json` records the five exact upstream revisions from
section 15 of the specification. Install them using Foundry:

```sh
bash contracts/scripts/bootstrap-deps.sh --dry-run
bash contracts/scripts/bootstrap-deps.sh
bash contracts/scripts/bootstrap-deps.sh --check
forge config --root contracts
forge build --root contracts
forge test --root contracts
```

The bootstrap uses `forge install --no-git` with exact revision selectors. It does
not execute downloaded installation scripts. Dependency license files are retained.
Foundry 1.5.1 did not generate a `foundry.lock` for this installation mode;
`dependencies.lock.json` records the exact commits and source hashes. The validated
source revision is `664e88c8c27ce4aacc87bf1f1d925eb3afb2016c`.

Source hashes are SHA-256 over sorted source files: relative POSIX path, NUL,
file bytes, NUL. Core's `contracts/test/utils` directory is included because its real-core
routers import CurrencySettler. Hashes were recorded after the pinned installation.
The bootstrap verifies existing sources before skipping installation and fails
without overwriting mismatched files. `--check` verifies without installing.

Automatic remappings are disabled. Both core import prefixes resolve to the same
top-level `lib/v4-core/` directory, including imports from nested packages.
The selected core uses Solmate at gitlink
`4b47a19038b798b4a33d9749d25e570443520647`; its source hash is also locked.
Compiler metadata from `contracts/out/Compatibility.t.sol/CompatibilityTest.json` contains
79 sources. All core imports resolve under `lib/v4-core/`; the only compiled
nested dependency is Solmate's `src/auth/Owned.sol`. No second core is used.

OpenZeppelin Contracts supplies token-transfer and reentrancy utilities. The separate
OpenZeppelin Uniswap Hooks package supplies the BaseHook selected by the PRD.
Neither package is a protocol requirement of Uniswap v4 itself.

## Initial inspection

- Installed Forge: 1.5.1-stable, commit `b0a9dd9ceda36f63e2326ce530c10e6916f4b8a2`.
- Project Node: 24.15.0; pnpm: 10.25.0; Python: 3.14.0.
- The root forge-std checkout was advanced to the pinned PRD revision during the
  root-layout consolidation.
- All five PRD dependencies are now installed through Forge under `lib/`.
  The compatibility tests pass.
- OZ commit `bd5287c4a9f5c22c2393f7587a9b357662916115` has tag `v1.1.1` but its
  package.json reports `1.2.1`. Commit and source hashes identify this build.
- The initial archive attempt failed sandbox DNS and its escalation was declined.
  The later Forge installation was approved and completed.
- On 4 November 2026 the temporary nested Foundry root was consolidated into the
  repository root at the user's request. On 18 November 2026 the Foundry project
  was moved back under `contracts/`, while the pinned dependencies stayed in the
  repository-root `lib/` and `foundry.toml`/`remappings.txt` were updated to
  resolve them through `../lib`. There is still one explicit dependency graph.
