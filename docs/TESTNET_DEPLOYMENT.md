# Unichain Sepolia beta deployment

## Factory versions

The factory in this source release pins one PoolManager and the five component creation-code hashes at deployment. It constructs all constructor arguments on chain. The deployment script verifies the runtime, PoolManager and hashes before writing the factory record. Run `pnpm contracts:build` before running the deployment tool or backend so both use the approved artifacts.

The current Unichain Sepolia factory is `0xe94d5e08d9b819ff39582a0ae2a85131390026d2` (deployed in block 69,136,892). It adds staged creation (`createMandateCore` + `attachSupport`) so each wallet transaction stays under the EIP-7825 gas cap. The release check reads back the factory runtime, PoolManager and all five component approvals. [Public receipt](https://sepolia.uniscan.xyz/tx/0xabfd419196e7d09ebf40fa1dc4f9fe2d7291abe8572932bd0aed4aa51110f139) · [Factory record](../deployments/factory-1301.json)

### Historical beta deployments

The earlier factory at `0x76b6a700a01949692de2ae48c4316a059959d699` issued mandates before code approval was introduced. Its first mandate used these components:

- Hook `0x6e6b9d43751d8c80cbfad4f06e2d03fea7022fc0` (ends in `2fc0` = correct permission flags)
- Vault `0x286d06e9aa986fd09794c6ec431d3a8c1b65db0b`
- Escrow `0x0ab1b3b76ba6d3a4c9f568050e99c62ffd3e21c6`
- Registry `0x5a7febecbae48315a76200d7df705321dc8e58f3`
- FollowerBook `0xdef640d3773ddb175d2e3e6b2148e888244ac85c`

Unichain Sepolia enforces EIP-7825 (transaction gas cap 2²⁴ ≈ 16.7M). A single
five-contract creation costs ~13.7M gas, which some wallets reject after adding
their own buffer ("gas limit too high"). Creation is therefore staged into two
transactions: `createMandateCore` (hook/vault/escrow, ~11.5M gas) and
`attachSupport` (registry/follower book, ~2.3M gas). Both are verified live. The
frontend performs both confirmations automatically; `pnpm create:mandate` and
the judge flow use the same path.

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

## Native release and judge flow

Use Node 24, pnpm, Foundry and Solidity 0.8.26. The backend reads the compiled artifacts from `contracts/out`. From the repository root:

```sh
pnpm --dir backend install --frozen-lockfile
pnpm --dir frontend install --frozen-lockfile
pnpm contracts:build
pnpm contracts:test
pnpm test
pnpm build
pnpm --dir frontend exec playwright install chromium
pnpm test:judge
pnpm preflight:factory
```

For Sepolia, configure `contracts/.env.deploy` from its example and use the existing mock tokens, lens, swap router and PoolManager recorded in `deployments/1301.json`. The preflight checks chain identity, infrastructure code, deployment gas and signer balance. It sends no transaction. When ready to broadcast, run `pnpm deploy:factory` once. The deployment tool verifies the registered bytecode hashes and writes `deployments/factory-1301.json` with the factory address and issuance block. Repeating the command reuses the recorded matching release.

Use `backend/.env.backend.example` and `frontend/.env.frontend.example` as templates. Both apps load their service env files directly. The backend discovers the new factory record automatically. Remove legacy `FACTORY_ADDRESS` and `INDEXER_START_BLOCK` overrides for this release and use a fresh index database. Set `FRONTEND_ORIGIN` to the browser origin when hosting the API separately. Build with the intended public RPC and API URLs before starting the frontend.

```sh
pnpm --dir backend start
# In a separate terminal
pnpm --dir frontend build
pnpm --dir frontend start
```

1. Open the landing page and connect the manager wallet. Mint mock USDC and mock WETH. Each signing wallet needs testnet ETH for gas. A separate buyer or follower can visit this same page to mint their mock USDC.
2. Select **Create mandate**. Choose the service budget, buyer and duration. The frontend estimates the exact factory call, checks the chain limit and simulates at that gas before asking for a signature. The confirmed creation receipt opens the new escrow. Share that mandate URL with the other wallets.
3. On the mandate page, approve and fund the buyer budget. Enroll any followers before activation. For the default 1:1 demo the manager deposits 1,000 of each asset, places the initial range and activates the three-minute window.
4. Approve the mock swap, move the price below the range and allow some shortfall time. Use **Repair liquidity** while the mandate is active and check that the depth qualifies again.
5. After expiry, finalize and claim the buyer refund. Claim the manager and platform earnings and redeem each follower’s principal and yield. Use real block time on Sepolia and inspect confirmed transactions on Uniscan.

The native rehearsal launches its own Anvil, API, production frontend and Chromium wallets. It advances the local clock between stages and saves full receipts and the settlement reconciliation under `data/judge-*/receipts.json`. The historical addresses above identify the earlier beta.
