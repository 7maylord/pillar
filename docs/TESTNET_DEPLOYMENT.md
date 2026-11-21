# Unichain Sepolia beta deployment

## Long-lived factory (new)

`PillarFactory` is deployed once at
`0x76b6a700a01949692de2ae48c4316a059959d699` (record in
`deployments/factory-1301.json`). It is chain-agnostic: `PoolManager` and mandate
terms are passed per `createMandate` call. One deployment can create unlimited
hook/vault/escrow/registry/follower-book stacks via CREATE2, each with an
off-chain mined hook address carrying the `0x2fc0` permission flags. The factory
verifies the mined address, the bootstrapper bindings and the pool binding
on-chain before initializing the pool and wiring the registry/follower split.
Mandate #1 was created through the factory and is indexed by the API:

- Hook `0x6e6b9d43751d8c80cbfad4f06e2d03fea7022fc0` (ends in `2fc0` = correct permission flags)
- Vault `0x286d06e9aa986fd09794c6ec431d3a8c1b65db0b`
- Escrow `0x0ab1b3b76ba6d3a4c9f568050e99c62ffd3e21c6`
- Registry `0x5a7febecbae48315a76200d7df705321dc8e58f3`
- FollowerBook `0xdef640d3773ddb175d2e3e6b2148e888244ac85c`

The full flow is wired: `POST /factory/build` mines the hook salt off-chain and
returns calldata; `pnpm create:mandate` submits it; `GET /factory` discovers all
mandates from indexed `MandateCreated` events; the dashboard shows the list and
a "Create mandate" form. Verified in a headless browser: the create button and
Mandate #1 both render with no JS errors.

Deployed 2026-11-20 from commit `pnpm deploy:unichain`. Manifest:
`deployments/1301.json` (also copied to `frontend/public/deployment.json`).

- Chain: Unichain Sepolia, chain ID 1301
- v4 PoolManager: `0x00B036B58a818B1BC34d502D3fE730Db729e62AC`
- Hook: `0xB211B4d03f1F42b2B5d777187ffD700fCe2fafC0`
- Vault: `0x2BDbc1755D2c381d3a49d119BE4401E896979424`
- Escrow: `0x58672cB7c820D8c5F7FAF15fc4055fE9095FeDEB`
- Deployer: `0xcd01c28af7c6d6d7bb41185f0cf03b733ec5c4f0`
- CuratorRegistry: `0x6de0f6cbc27e4f2773fe0a06476dd70dc9ab3942`
- FollowerBook: `0xe39109f800924000668e799d6cd524126998ec83`
- Lens: `0x3add789c61a5301355ce9175c537be588a7bb456`
- Mock assets: `0x98dd29a426fa27ead409d999aef12db4e1e50610` (USDC, 6 decimals,
  payment token) and `0xbc2e6dd5b287a2407c6abe49f5cb6418f0401e90` (WETH,
  18 decimals). `TestToken.mint` is permissionless by design for beta testing.

The mandate is **Funded, not activated**. Beta users can connect a wallet, switch
to Unichain Sepolia, click Activate, observe the measured service clock, and
finalize/claim after the 1-hour duration.

## Running the integrated stack

```
cp contracts/.env.deploy.example contracts/.env.deploy   # set PRIVATE_KEY to redeploy
cp backend/.env.backend.example backend/.env.backend
cp frontend/.env.frontend.example frontend/.env.frontend
docker compose up -d --build
```

Verified live: `/health` reports chain 1301 and an indexed head tracking the
chain; `/mandates`, `/mandates/:escrow`, `/mandates/:escrow/followers` and
`/curators` return chain data. Headless Chrome loads the dashboard with the
BETA TESTNET banner, the Funded lifecycle, Indexed API source, Activate and
Connect-wallet controls, follower book and curator record, with no JS errors.

Notes for beta ops:
- The public RPC prunes deployment-era logs. On a fresh indexer DB set
  `INDEXER_START_BLOCK` to a recent block (the indexer otherwise backfills from
  the deployment block and the RPC returns `pruned history unavailable`).
- Local runs must point `NEXT_PUBLIC_READ_API_URL` at the active backend port;
  `frontend/.env.frontend.example` assumes the default 3001.
- Docker Desktop was paused during verification, so the same checks were run
  with backend/frontend processes started directly against the testnet env.

## Caveats

Mock assets, no independent audit, no external price oracle, no asset allowlist.
See [readiness](TESTNET_READINESS.md) and [security](SECURITY.md). This is a
beta testnet environment, not a production deployment.
