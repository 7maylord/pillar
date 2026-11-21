# M1 measurement implementation

`contracts/src/libraries/DepthMath.sol` implements the P0 metric from section 8:
conservative, contiguous, fee-exclusive curve-input capacity in each direction,
bounded by terminal movement of the canonical raw token1/token0 pool price.
`PositionRegistry.sol` supplies at most three authoritative core positions.
These libraries are exercised through the M1 measurement fixture and the M2
`PillarHook`, which adds the service clock and escrow binding.

## Units and bounds

`capacity0` is raw token0 input while canonical price decreases. `capacity1` is raw
token1 input while price increases. Neither includes LP fees, protocol fees, gas,
idle tokens or collected fees. Qualification must compare both raw capacities to
their raw targets without adding any tolerance.

The fixed basis-point limit is 1–1,000. `multipliers()` is intended to run once at
deployment. It constructs lower/upper Q96 square-root multipliers using integer
ceil/floor rounding respectively. `priceBounds()` applies full-precision
multiplication with the same rounding directions. The upper result remains a
uint256 until it has been clamped, avoiding overflow in an early uint160 cast.

Core requires swap limits strictly inside its global square-root boundaries, so
the lower limit is tightened to `MIN_SQRT_PRICE + 1` and the upper to
`MAX_SQRT_PRICE - 1`. A direction with no remaining representable width returns
zero capacity and its current price as the stopping point. The current price may
equal `MIN_SQRT_PRICE`, as permitted at core initialization.

Each directional walk sorts and deduplicates at most eight points: six range
endpoints, the current price and the price limit. It visits at most seven segments,
checks at most three ranges per segment, and stops at the first segment without
liquidity. Endpoint coverage uses the segment interior, so a range ending exactly
at the current price contributes only in the decreasing direction. There is no
tick scan, simulated swap or token transfer in the measurement code.

`stop0` and `stop1` expose the first gap or band endpoint for validation. Core can
cross an empty gap; the metric intentionally gives no credit to ranges beyond it.

## Registry and overflow bounds

The hook must authenticate the PoolManager, PoolId and bound vault before calling
the registry. `validate()` checks ordered, globally valid, tick-aligned ranges,
deterministic salt `keccak256(abi.encode(tickLower, tickUpper))`, available slots,
signed liquidity-delta bounds and core's maximum liquidity per tick.

`refresh()` must follow the corresponding successful core modification. It reads
the resulting position from StateLibrary using the actual owner, range and salt.
It does not derive liquidity from requested amounts. New slots cache square-root
endpoints; partial changes update liquidity; zero liquidity releases a slot. A
zero-delta fee poke preserves a nonzero position. Existing ranges can grow even
when all three slots are occupied.

For every supported core tick spacing, three times the per-tick liquidity cap fits
in uint128. Thus any sum from three accepted positions fits the amount-delta APIs.
Tests check this across randomized spacings and execute swaps with three overlapping
positions at the actual core cap. The pure math function still uses a checked cast
to reject unsupported synthetic overflowing sums.

## Independent model and rounding evidence

`contracts/scripts/depth-reference.py` uses 240-digit Decimal square roots and arbitrary-
precision Fraction integration. It imports no Solidity code, core math port, RPC
or SDK. Integer inequalities independently prove each generated multiplier and
price band rounds inward. The model integrates liquidity at segment midpoints.

The checked-in JSON has **118 vectors**, including 96 randomized cases with seed
`0xd3e7` (54247). It covers the 3,000 USDC/WETH example and reversed token ordering,
overlap, adjacency, one-sided endpoints, gaps, one-unit widths, liquidity extremes
and both global price limits. Synthetic raw-range vectors are distinct from the
tick-aligned positions used in real-core integration tests.

Solidity must match each generated integer capacity, multiplier and stopping
price **exactly**. There is no tolerance against these rational reference results.
Relative to the exact integral over the tightened band, flooring seven segments
loses less than seven raw units per side. This is distinct from the additional
conservative reduction caused by tightening the price bounds.

For fee-free real-core swaps to the same stopping price, the tests require:

```text
measured capacity <= actual core net input
actual core net input - measured capacity <= 14 raw units
```

The bound follows from at most seven downward-rounded measurement segments and
eight upward-rounded core steps: their difference is strictly less than 15, hence
at most 14 integer units. The extra core step accommodates a bitmap word boundary.
For these tests, spacing is 60 and the largest band is 1,000 bps, spanning fewer
than 1,055 ticks in either direction versus 15,360 ticks per bitmap word. This
test-only bound must be rederived if spacing or the price band changes; it is
never added to a capacity or eligibility comparison.

A separate single-segment case proves gross input equals fee-free input plus the
rounded LP fee, and then repeats with both LP and protocol fees. The measured
capacity stays unchanged. The reversed 6/18-decimal pair meets the same economic
targets but has different capacities because reciprocal percentage bands are
not symmetric. Display conversion is deferred to the frontend milestone.

## Reproduce

```sh
python3 contracts/scripts/depth-reference.py --check
forge test --root contracts --offline --fuzz-seed 0xd3e7 -vv
```

Regenerate intentionally changed vectors with `python3 contracts/scripts/depth-reference.py`.
CI checks the committed fixtures against the independent generator.

Amount deltas, full-precision arithmetic and core-state reads reuse pinned Uniswap
libraries; integer square roots reuse OpenZeppelin Math. Original dependency
licenses remain intact. The measurement hook fixtures include callback counters
and address mining in tests; their test gas totals are not product swap-gas figures.
