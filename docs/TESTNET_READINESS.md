# Testnet release readiness

The November beta addresses and the current factory release are listed in [the deployment guide](TESTNET_DEPLOYMENT.md). The release reuses the existing Sepolia infrastructure and issues fresh, verified mandate stacks through the revised factory.

Run the native contract and backend suites, the browser judge rehearsal and the read-only Sepolia factory preflight before broadcasting. The rehearsal checks mandate creation, two follower deposits, vault funding, a real v4 swap, a wallet-signed repair, expiry and the buyer refund against mined receipts. Its mock assets and accelerated local clock are explicit in the deployment guide.

The new factory was confirmed in block 68,884,269. Remaining public evidence includes a judge's mandate creation receipt and its repair, settlement and refund receipts. [Factory deployment receipt](https://sepolia.uniscan.xyz/tx/0x016777bbc03cb79686ad8afa019eb431a01f47bc30fbef2af7fe93a614523173)
