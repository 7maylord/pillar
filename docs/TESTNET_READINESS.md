# Testnet beta readiness

Date: 2026-11-20. Status: **deployed to Unichain Sepolia beta**.

The full stack is deployed and the Dockerized backend/frontend are verified
against it. See [the deployment record](TESTNET_DEPLOYMENT.md) for addresses and
verification steps. Mock assets and the remaining caveats below still apply.

Progress since this assessment: `PillarDeployer` no longer restricts chain ID;
`contracts/scripts/deploy-unichain.ts` deploys the full stack to Unichain Sepolia
(chain 1301, v4 `PoolManager` `0x00B036B58a818B1BC34d502D3fE730Db729e62AC`)
using mock test tokens and a funded `PRIVATE_KEY`; backend and frontend config
are chain-aware; and `Dockerfile.backend`, `Dockerfile.frontend` and
`docker-compose.yml` package the integrated stack. Actual deployment and Docker
integration testing still require a funded key and a running Docker daemon.

## What works today

- Contracts build, pass 132 Solidity tests and a Medusa campaign, and stay
  within EIP-170.
- Backend consumes ABIs generated from the current build; 19 Node tests pass.
- Frontend builds, typechecks and passes both Playwright checks against a locally
  deployed and settled mandate. The dashboard shows the mandate, depth,
  settlement, timeline, curator leaderboard and follower book.

## Blockers (must fix before any public testnet)

1. **Contracts are local-only.** `PillarDeployer` rejects every chain except
   31337. The local deploy script uses Anvil keys, mines a v4 hook address and
   deploys mock `LocalToken` assets with a raw-parity pool price. There is no
   testnet deployment path or real token/pool configuration.
2. **Backend rejects non-local manifests.** `loadConfig` requires
   `chainId === 31337 && mock`, defaults RPC to localhost and uses no asset
   allowlist. The keeper uses public Anvil keys.
3. **Frontend is hardcoded to Foundry/31337.** Wallet connection switches to
   `0x7a69`, the direct fallback rejects other chains, RPC defaults to
   `127.0.0.1:8545`, the banner says LOCAL DEMO, and state comes from a locally
   written `deployment.json`.
4. **Operational gaps.** No hosted read API, manifest distribution, monitoring,
   alerting, incident/pause procedure, independent audit or fork rehearsal.
5. **Economic limits.** The metric is local curve capacity, not external fair
   value; there is no oracle policy, MEV analysis or asset allowlist.

## Required work

- A chain-agnostic deployer and deployment script (real pool/token parameters,
  no Anvil key assumptions), plus deployment to a chosen testnet.
- Chain-aware config across contracts/backend/frontend driven by env/manifest,
  with wallet network switching to the deployed chain.
- Hosted backend + static frontend with manifest distribution.
- Re-run the full verification suite on the testnet deployment, then obtain an
  independent security review before inviting users.

This document is a readiness assessment, not a deployment approval.
