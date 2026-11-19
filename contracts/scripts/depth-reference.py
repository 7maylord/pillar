#!/usr/bin/env python3
"""Independent Decimal/Fraction model. No Solidity, TickMath port, RPC or FFI."""
import argparse
from decimal import Decimal, localcontext, ROUND_CEILING, ROUND_FLOOR
from fractions import Fraction
import json
from pathlib import Path
import random

Q96 = 1 << 96
MIN_PRICE = 4295128739
MAX_PRICE = 1461446703485210103287273052203988822378723970342
SEED = 0xD3E7
OUTPUT = Path(__file__).resolve().parents[1] / "test/fixtures/depth-vectors.json"


def sqrt_scaled(value, rounding=ROUND_FLOOR):
    with localcontext() as context:
        context.prec = 240
        return int((Decimal(value).sqrt() * Q96).to_integral_value(rounding=rounding))


def at_tick(tick):
    with localcontext() as context:
        context.prec = 240
        # Mathematical endpoints, passed as raw Q96 inputs; not claimed bit-identical to core TickMath.
        return max(MIN_PRICE, min(MAX_PRICE, sqrt_scaled(Decimal("1.0001") ** tick, ROUND_CEILING)))


def multipliers(bps):
    with localcontext() as context:
        context.prec = 240
        lower = sqrt_scaled(Decimal(10000 - bps) / 10000, ROUND_CEILING)
        upper = sqrt_scaled(Decimal(10000 + bps) / 10000)
    assert (lower - 1) ** 2 * 10000 < (10000 - bps) * Q96 ** 2 <= lower ** 2 * 10000
    assert upper ** 2 * 10000 <= (10000 + bps) * Q96 ** 2 < (upper + 1) ** 2 * 10000
    return lower, upper


def measure(price, bps, ranges):
    m0, m1 = multipliers(bps)
    down = min(price, max(MIN_PRICE + 1, (price * m0 + Q96 - 1) // Q96))
    up = max(price, min(MAX_PRICE - 1, price * m1 // Q96))
    assert Fraction(down, price) ** 2 >= Fraction(10000 - bps, 10000)
    assert Fraction(up, price) ** 2 <= Fraction(10000 + bps, 10000)
    result = dict(lowerMultiplier=m0, upperMultiplier=m1, lower=down, upper=up)
    for direction, limit in enumerate((down, up)):
        points = sorted({price, limit} | {
            endpoint for a, b, liquidity in ranges if liquidity for endpoint in (a, b)
            if min(price, limit) < endpoint < max(price, limit)
        }, reverse=direction == 0)
        capacity, stop, exact = 0, price, Fraction(0)
        for start, end in zip(points, points[1:]):
            midpoint = Fraction(start + end, 2)
            liquidity = sum(liquidity for a, b, liquidity in ranges if a < midpoint < b)
            if not liquidity:
                break
            a, b = sorted((start, end))
            amount = (liquidity * Q96 * (Fraction(1, a) - Fraction(1, b)) if direction == 0
                      else Fraction(liquidity * (b - a), Q96))
            capacity += amount.numerator // amount.denominator
            exact += amount
            stop = end
        # Flooring every segment cannot overstate the independent exact rational integral.
        assert capacity <= exact and exact - capacity < 8
        result[f"capacity{direction}"] = capacity
        result[f"stop{direction}"] = stop
    return result


def vectors():
    cases = []

    def add(name, price, bps, ranges):
        assert MIN_PRICE <= price < MAX_PRICE and len(ranges) <= 3
        cases.append(dict(name=name, price=price, bps=bps, ranges=ranges + [(0, 0, 0)] * (3 - len(ranges)),
                          **measure(price, bps, ranges)))

    full = (MIN_PRICE, MAX_PRICE, 4 * 10**16)
    add("empty", Q96, 100, [])
    add("constant", Q96, 100, [full])
    with localcontext() as context:
        context.prec = 240
        price = Decimal("3e-9")
        add("weth-usdc", sqrt_scaled(price), 100, [(at_tick(-196800), at_tick(-195600), 4 * 10**16)])
        add("usdc-weth", sqrt_scaled(1 / price), 100, [(at_tick(195600), at_tick(196800), 4 * 10**16)])
        example0 = Decimal(4 * 10**16) / price.sqrt() * (1 / Decimal("0.99").sqrt() - 1)
        example1 = Decimal(4 * 10**16) * price.sqrt() * (Decimal("1.01").sqrt() - 1)
        assert abs(example0 / 10**18 - Decimal("3.679100077352252462")) < Decimal("1e-18")
        assert abs(example1 / 10**6 - Decimal("10927.201102")) < Decimal("1e-6")
    add("adjacent-at-price", Q96, 100, [(at_tick(-60), Q96, 10**18), (Q96, at_tick(60), 2 * 10**18)])
    add("overlapping", Q96, 1000, [(at_tick(-120), at_tick(120), 10**18), (at_tick(-60), at_tick(180), 2 * 10**18), (at_tick(-180), at_tick(60), 3 * 10**18)])
    add("gap-after-depth", Q96, 1000, [(at_tick(-60), at_tick(60), 10**18), (at_tick(120), at_tick(180), 10**18), (at_tick(-180), at_tick(-120), 10**18)])
    add("gap-at-price", Q96, 1000, [(at_tick(60), at_tick(120), 10**18), (at_tick(-120), at_tick(-60), 10**18)])
    add("only-below", Q96, 100, [(at_tick(-120), Q96, 10**18)])
    add("only-above", Q96, 100, [(Q96, at_tick(120), 10**18)])
    for price in (MIN_PRICE, MIN_PRICE + 1, MIN_PRICE + 2, MAX_PRICE - 2, MAX_PRICE - 1):
        for bps in (1, 1000):
            add(f"extreme-{price}-{bps}", price, bps, [(MIN_PRICE, MAX_PRICE, (1 << 128) - 1)])
    add("tiny-one-unit-segments", Q96, 1, [(Q96 - 1, Q96 + 1, 1)])
    add("max-summed-liquidity", Q96, 1000, [(MIN_PRICE, MAX_PRICE, ((1 << 128) - 1) // 3)] * 3)
    rng = random.Random(SEED)
    for case in range(96):
        tick = rng.randint(-850000, 850000)
        price = at_tick(tick) + rng.choice((-1, 0, 1))
        ranges = []
        for _ in range(rng.randint(1, 3)):
            start = tick + rng.randint(-2000, 500)
            end = start + rng.randint(1, 2500)
            ranges.append((at_tick(start), at_tick(end), rng.randint(1, (1 << 110))))
        add(f"seed-{SEED}-{case}", price, rng.randint(1, 1000), ranges)
    return cases


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    cases = vectors()

    def encode(value):
        if isinstance(value, int):
            return str(value)  # Keep raw token quantities exact in downstream JSON consumers.
        if isinstance(value, (list, tuple)):
            return [encode(item) for item in value]
        if isinstance(value, dict):
            return {key: encode(item) for key, item in value.items()}
        return value

    content = json.dumps(encode(dict(seed=SEED, count=len(cases), vectors=cases)), indent=2) + "\n"
    if args.check:
        if not OUTPUT.exists() or OUTPUT.read_text() != content:
            raise SystemExit("Reference fixture is stale; run python3 scripts/depth-reference.py")
    else:
        OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT.write_text(content)
    print(f"{'Verified' if args.check else 'Generated'} {len(cases)} independent depth vectors (seed {SEED})")


if __name__ == "__main__":
    main()
