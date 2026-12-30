// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ISwapVenue — any swap service
/// @notice One adapter per venue; the router never knows a venue's ABI.
///
///         Conventions:
///           - `swap` pulls exactly `amountIn` of `tokenIn` from msg.sender (the
///             router approved it), or receives `msg.value == amountIn` when
///             `tokenIn == address(0)`, and delivers at least `minOut` of
///             `tokenOut` to `to`.
///           - `to` must receive the output on the token's own terms: an ERC-20
///             balance delta, or a native send when `tokenOut == address(0)`.
///           - `quote` is a view. A venue with no on-chain view quote (Uniswap
///             v3/v4 Quoters compute by reverting) returns 0; the caller then
///             supplies its own `minOut` from an off-chain quoter. `quote`
///             must never be trusted as a delivery guarantee — the router
///             measures the balance delta either way.
interface ISwapVenue {
    /// @notice A short human-readable name ("univ2", "univ3", "univ4", ...).
    function name() external view returns (string memory);

    /// @notice Amount out for `amountIn` right now (view). 0 = no on-chain quote.
    function quote(address tokenIn, address tokenOut, uint256 amountIn, bytes calldata data)
        external
        view
        returns (uint256 amountOut);

    /// @notice Execute the swap. Payable for native (`tokenIn == address(0)`).
    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minOut,
        address to,
        bytes calldata data
    ) external payable returns (uint256 amountOut);
}
