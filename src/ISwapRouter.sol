// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "./IWrapperAdapter.sol";

/// @title StepKind — the four things a route step can be
/// @notice `UNWRAP` and `WRAP` move one wrapper layer; `VENUE` is a swap hop on
///         any venue; `INNER_SWAP` nests another `Step[]` (the same executor
///         runs it with the running amount).
library StepKind {
    uint8 internal constant UNWRAP = 0;
    uint8 internal constant WRAP = 1;
    uint8 internal constant VENUE = 2;
    uint8 internal constant INNER_SWAP = 3;
}

/// @title Step — one leg of a swap path
/// @notice `tokenIn` / `tokenOut` are `address(0)` for native ETH.
///
///         Per kind:
///           - UNWRAP: `target` = the wrapper adapter, `tokenIn` = the wrapper,
///             `tokenOut` = its inner token.
///           - WRAP: `target` = the wrapper adapter, `tokenIn` = the inner token,
///             `tokenOut` = the wrapper.
///           - VENUE: `target` = the venue adapter, `data` = venue calldata
///             (pool key, fee tier, route path, ...).
///           - INNER_SWAP: `data` = `abi.encode(Step[])`; the nested path's
///             first `tokenIn` and last `tokenOut` must match this step's.
struct Step {
    uint8 kind;
    address target;
    address tokenIn;
    address tokenOut;
    uint256 minOut;
    bytes data;
}

/// @title ISwapRouter — the explicit-path swap executor
/// @notice The router executes only the `Step[]` the caller supplies; it never
///         picks a venue and never reads the discovery registry. Every step is
///         measured by balance delta, so a lying wrapper or venue can only cause
///         a revert (or an amount the caller's `minOut` rejects).
interface ISwapRouter {
    /// @notice Execute `steps` with `amountIn` of `steps[0].tokenIn`.
    /// @param recipient who receives the final output
    /// @param amountIn the input amount; for a native input it must equal msg.value
    /// @param steps the explicit path
    /// @param minOut floor for the whole route
    /// @param deadline 0 = no deadline, else the route reverts after it
    /// @return amountOut the measured output delivered to `recipient`
    function swapPath(
        address recipient,
        uint256 amountIn,
        Step[] calldata steps,
        uint256 minOut,
        uint256 deadline
    ) external payable returns (uint256 amountOut);

    /// @notice The view quote for the same path (the executor's rounding).
    ///         Returns 0 when a venue on the path has no on-chain view quote.
    function quotePath(Step[] calldata steps, uint256 amountIn) external view returns (uint256 amountOut);

    /// @notice Walk the wrapper→inner graph from `token` through `adapters`
    ///         until no adapter claims the current token (no depth cap; a cycle
    ///         reverts `WrapperCycle`). Returns `[token, …, base]`.
    function anchorOf(address token, IWrapperAdapter[] calldata adapters)
        external
        view
        returns (address[] memory chain);
}
