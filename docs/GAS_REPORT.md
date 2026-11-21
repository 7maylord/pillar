# Gas and bytecode report

Measured on Forge 1.5.1 with Solidity 0.8.26, Cancun, optimizer 200 runs. The
swap comparison uses the same real PoolManager operation and a minimal hook with
the same seven permission flags. Values are execution gas from deterministic
Forge tests, not mainnet fee quotes.

| Scenario | Minimal hook | Pillar | Incremental |
| --- | ---: | ---: | ---: |
| One range, steady qualification | 114,092 | 186,597 | 72,505 |
| One range, transition | 147,324 | 218,335 | 71,011 |
| Three ranges, steady qualification | 114,092 | 189,921 | 75,829 |
| Three ranges, transition | 209,956 | 283,471 | 73,515 |

The accepted P0 incremental swap budget is **200,000 gas**. The worst measured
case is 75,829, leaving 124,171 gas of headroom. This budget is a prototype gate,
not a claim that every chain or future version has the same cost.

| Operation | Gas |
| --- | ---: |
| Activate | 77,627 |
| Add liquidity | 522,668 |
| Checkpoint | 33,435 |
| Claim | 72,602 |
| Finalize | 204,388 |
| Remove liquidity | 201,134 |
| Repair | 618,411 |

Production runtime bytecode is below the EIP-170 limit: hook 16,406 bytes,
vault 20,434, escrow 8,068, atomic deployer 3,437, and lens 1,343. The vault is
the tightest artifact with 4,142 bytes of runtime headroom.

Reproduce with `pnpm contracts:gas` and `forge build --root contracts --offline --sizes`. The
asserted snapshots are in `contracts/snapshots/`; the comparable fixtures are in
`contracts/test/integration/Gas.t.sol` and `contracts/test/fixtures/MinimalHook.sol`.
