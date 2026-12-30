# SPEC: wrapper-aware swaps

Status: v1 · 2026-12-30

## 1. The model

A wrapper token `W = wrap(I)`. Liquidity is only ever needed for the **inner**
token `I`, never for `W`. A swap `W1 → W2` is an explicit path:

```text
unwrap W1 → … → base1  ·  venue swap base1 → base2  ·  wrap base2 → … → W2
```

One atomic transaction, one step per wrapper layer, one step per venue hop,
explicit per-layer `minOut`, no dust left at the router.

## 2. The three interfaces

- **`IWrapperAdapter`** — `claims(wrapper)`, `innerOf(wrapper)`,
  `previewUnwrap(wrapper, amount)`, `previewWrap(wrapper, more)`, `unwrap`,
  `wrap`. Adapters sit **outside** the wrappers; no wrapper is rewritten.
  `address(0)` as an inner means native ETH.
- **`ISwapVenue`** — `name()`, `quote(tokenIn, tokenOut, amountIn, data)`,
  `swap(tokenIn, tokenOut, amountIn, minOut, to, data)`. Any venue: Uniswap
  v2/v3/v4, an aggregator, a custom pool.
- **`ISwapRouter`** — `swapPath(recipient, amountIn, steps, minOut, deadline)`,
  `quotePath(steps, amountIn)`, `anchorOf(token, adapters)`.
  A `Step` is `{kind, target, tokenIn, tokenOut, minOut, data}` with
  `kind ∈ {UNWRAP=0, WRAP=1, VENUE=2, INNER_SWAP=3}`.

## 3. The anchor walk

`anchorOf(token, adapters)` follows `claims → innerOf` until no adapter claims the
current token; the result is `[token, …, base]`. **No depth cap**; a repeated
token reverts `WrapperCycle`. Adapters are supplied per call (the executor never
reads a registry).

## 4. The executor rules

1. **Pull once**: the first step's input is pulled from `msg.sender`
   (native input = `msg.value`, which must equal `amountIn`); for a native input
   the router's own balance snapshot is taken net of `msg.value`.
2. **Measure every step**: the output is `tokenOut.balanceOf(router) - before`
   (native: `.balance`), never a return value. A fee-on-transfer inner is
   therefore measured, not trusted.
3. **Exact approvals, reset**: each leg approves exactly the measured input to
   its target and revokes to zero after the call (USDT-safe).
4. **Per-step and route floors**: `step.minOut` after every step; the route's
   `minOut` on the final output.
5. **No residue**: after the final output is pushed to `recipient`, every token
   named in the path (including native) must be at its pre-call balance at the
   router — `ResidualBalance` otherwise.
6. **Native ETH**: `address(0)` in `tokenIn`/`tokenOut`; the router accepts ETH
   in `receive()` (intermediate and output legs) and forwards it.
7. **Deadline** (`0` = none) and **`nonReentrant`**.
8. **Nesting**: an `INNER_SWAP` step carries `abi.encode(Step[])`; its first
   `tokenIn` and last `tokenOut` must match the wrapper step; executed by the
   same executor (no second pull, no second residue check).

## 5. Adapters (current wrappers)

- **`Erc20WrapperAdapter`** (style 0 = `FakeableERC20`/`wrap`+`unwrap`; style 1 =
  OZ `ERC20Wrapper` `depositFor`/`withdrawTo`). 1:1; `wrap` wraps **what
  actually arrived** (fee-on-transfer safe). `FakeableERC20`'s `fake` leg is not
  part of the swap (`unwrap` burns real only).
- **`WethAdapter`** — WETH ↔ native ETH, inner `address(0)`.
- **`Erc4626Adapter`** — shares ↔ `asset()`; `previewRedeem` / `previewDeposit`
  (floors on redeem, matching `redeem`).
- **`ShareWrapperAdapter`** — named-inner basket shares (`sc.Token` style 0,
  `sc.ModularTokenCore` style 1); one adapter per (wrapper, inner) pair; `claims`
  answers true only for its own address, so a basket is never auto-claimed.
  `previewWrap` subtracts the `margin` deposit fee.
- No adapter for `OutcomeToken`-shaped tokens: their `wrap`/`unwrap` revert, so
  any path through them fails closed (the whole route reverts).

## 6. Venues

- **`UniswapV2Venue`** — `getAmountsOut` view quote; `swapExactTokensForTokens`;
  `data` = optional explicit path. ERC-20 only.
- **`UniswapV3Venue`** — `exactInputSingle`; `quote` returns 0 (the v3 Quoter
  computes by reverting — no on-chain view quote); `data` = `(uint24 fee, path)`.
- **`UniswapV4Venue`** — canonical `PoolManager` flash accounting: `unlock` →
  `unlockCallback` → `swap(PoolKey, SwapParams, hookData)`; settle the owed
  currency with `sync` + transfer + `settle` (native: `settle{value:}`), `take`
  the credit to `to`. Native ETH is `address(0)` (`currency0`). `data` =
  `abi.encode(PoolKey, bytes hookData, uint160 sqrtPriceLimitX96)`.
  `quote` returns 0 (V4Quoter reverts to compute). The caller supplies the
  `PoolKey` — `hooks` is part of the caller's trust boundary.
  PoolManager per chain: 1 `0x000000000004444c5dc75cB358380D2e3dE08A90`,
  10 `0x9a13f98Cb987694C9F086b1F5eB990EeA8264Ec3`,
  8453 `0x498581fF718922c3f8e6A244956aF099B2652b2fb`,
  42161 `0x360E68faCcca8cA495c1B759Fd9EEe466db9FB32`,
  11155111 `0xE03A1074c86CFeDd5C142C4F04F1a1536e203543`,
  84532 `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408`.

## 7. The registry is advisory

`WrapperRegistry` records `wrapper → adapter` and is **never read by the
executor** — a `Step` names its adapter explicitly. The registry exists for
quotes, UI and off-chain planning only. Anyone may write it; a wrong record
misleads only a planner that trusted it.

## 8. No authority

`SwapRouter` has no owner, no admin, no upgrade surface, holds no funds between
calls, and keeps only one reentrancy flag. `quotePath` is a pure view.

## 9. Tests

`forge test`: 33 tests — seam (claims/preview/round-trip, anchor walk with no
depth cap, cycle revert, registry advisory), executor (wrapper→wrapper through a
venue, native in/out, atomic failure, fee-on-transfer measured, per-leg/route
`minOut`, deadline, non-standard ERC-20, empty path, native value mismatch),
multi-wrapper (3-layer chain one step per layer, same-anchor no venue, nested
`INNER_SWAP`, quote == executed, ERC-4626 share swap, sc-share named inner + fee,
OutcomeToken-shape fail-closed), venues (v2 quote+swap, v3 no-quote swap, v4
native pool, v4 token→token, v4 minOut, v4 callback caller check).
