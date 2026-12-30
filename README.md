# swap — wrapper-aware swaps: swap the inner token, not the wrapper

`mythdao-gh/swap` (forge-only). A wrapper `W = wrap(I)` needs no liquidity of its
own: a swap `W1 → W2` is `unwrap W1 → inner → swap on any venue → wrap W2`, in
one atomic transaction.

Normative document: `spec/SPEC-wrapper-swaps.md`. Plan:
`eth/PLAN-wrapper-swaps.md` (in the eth workspace).

## What is here

- `src/IWrapperAdapter.sol` — the wrapper seam (sits outside the wrappers).
- `src/ISwapVenue.sol` — any swap service (`quote` + `swap`).
- `src/ISwapRouter.sol` — `Step`, `StepKind`, `ISwapRouter`.
- `src/InnerSwapRouter.sol` / `src/SwapRouter.sol` — the explicit-path executor
  (balance-delta per step, exact+reset approvals, no residue, native ETH,
  multi-wrapper per-layer steps, `INNER_SWAP` nesting, no owner).
- `src/adapters/Erc20WrapperAdapter.sol` — `underlying()` + `wrap`/`unwrap`
  (FakeableERC20) or `depositFor`/`withdrawTo` (OZ ERC20Wrapper).
- `src/adapters/WethAdapter.sol` — WETH ↔ native ETH.
- `src/adapters/Erc4626Adapter.sol` — vault shares ↔ `asset()`.
- `src/adapters/ShareWrapperAdapter.sol` — named-inner basket shares
  (`sc.Token` / `sc.ModularTokenCore`); one adapter per (wrapper, inner) pair.
- `src/venues/UniswapV2Venue.sol`, `UniswapV3Venue.sol`, `UniswapV4Venue.sol`.
- `src/WrapperRegistry.sol` — advisory discovery only; the executor never reads it.
- `src/SafeMove.sol`, `src/libraries/CodeScan.sol` — token-move and bytecode-probe
  helpers.

## Tests

```text
forge test
```

## Dependency rule

`lib/forge-std` is a commit-pinned git submodule. No path or workspace pins.
