# Human-narrated video script (under five minutes)

This is the recording script; the required human narration and public video must
be produced by the submitter.

- **0:00–0:35 — Problem.** Show the overview. Explain that a treasury purchases a
  measurable duration of directional local-pool depth, not APR or guaranteed fair
  execution.
- **0:35–1:10 — Terms.** Show the 12,000 USDC budget, targets, 1% local price band,
  duration, recipients, pool identity, and the separate manager-owned vault.
- **1:10–1:50 — Real integration.** Show the Anvil manifest, real PoolManager,
  mined seven-flag hook address, positions, idle inventory, and current capacity.
- **1:50–2:35 — Shortfall.** Run the demo swap and show qualification stop. Point
  out that the clock integrates time and same-timestamp liquidity cannot create
  credit.
- **2:35–3:20 — Repair.** Show the rejected oversized simulation, then the keeper
  planning, simulating, broadcasting, and reconciling the real operator repair.
  Show restored depth and explain the operator's bounded role.
- **3:20–4:05 — Follow the money.** Show the local two-follower repair test
  (`test_T22_OperatorRepairsShortfallAndExactServiceVector`). “The treasury
  paid for 50 minutes and claimed 2,000 mock USDC back. Pillar's fee recipient
  received 500. The manager kept 8,550 and shared 950. Alice supplied 60% of
  the follower deposits, so she earned 570. Bob earned 380. Both withdrew their
  original deposits.” Show the balance assertions. The older Anvil receipt
  file records the 9,500 manager allocation before any follower split.
- **4:05–4:45 — Why offer the split?** “Imagine you're a new curator competing
  for a treasury contract. You could pay upfront to advertise. Here you invite
  prospective customers to follow a real job, and you share your fee only for
  the time you deliver. They have a reason to watch how you handle a shortfall.
  Your bet is that one of them brings you your next mandate.” Show the vault
  and book separately. The vault deploys the manager's inventory. Follower
  USDC stays in the book. Customer conversion is the pitch hypothesis. Use the
  local mock-asset label throughout.

### Reproducing on the public beta (recommended for the final video)

The deployed factory is on Unichain Sepolia (chain 1301) at
`0xe94d5e08d9b819ff39582a0ae2a85131390026d2`. Anyone with a small amount of
testnet ETH can reproduce a complete lifecycle with:

```sh
PRIVATE_KEY=0x... pnpm test:hook
```

That script creates a mandate, mints the public mock assets, funds it, seeds
liquidity, activates, creates a shortfall with a mock swap, repairs it, then
finalizes and claims. It writes every transaction hash and the settlement to
`data/tester-1301-<id>.json`. A verified run produced 171 of 180 qualified
seconds and a 600 mock-USDC buyer refund. If you narrate that run instead of the
local 50-minute fixture, update the numbers on slides 1 and 4 and in the
3:20–4:05 section consistently.

Record a fresh deterministic run, keep transaction hashes visible, use a human
voice, export below five minutes, and publish at a URL accessible without sign-in.
