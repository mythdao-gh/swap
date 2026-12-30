// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IWrapperAdapter — one wrapper kind's adapter
/// @notice The seam between a wrapper token and the swap router. Adapters sit
///         OUTSIDE the wrappers: they inspect and call the wrapper's existing
///         entry points, so no wrapper is rewritten.
///
///         `address(0)` as an inner token means **native ETH**. Because that is
///         also the natural "nothing" value, membership is answered by `claims`
///         and `innerOf` is only meaningful when `claims(wrapper)` is true.
interface IWrapperAdapter {
    /// @notice Whether this adapter claims `wrapper`.
    function claims(address wrapper) external view returns (bool);

    /// @notice The inner token `wrapper` unwraps to (meaningful only when
    ///         `claims(wrapper)`). `address(0)` means native ETH.
    function innerOf(address wrapper) external view returns (address inner);

    /// @notice What `unwrap` of `amount` wrapper would return as inner (view).
    ///         `amount == 0` asks for the 1-unit rate.
    function previewUnwrap(address wrapper, uint256 amount) external view returns (uint256 innerAmount);

    /// @notice What `wrap` of `innerAmount` inner would mint as `wrapper` (view).
    function previewWrap(address wrapper, uint256 innerAmount) external view returns (uint256 wrappedAmount);

    /// @notice Pull `amount` of `wrapper` from msg.sender (already approved) and
    ///         deliver the inner token to `to`. Returns the inner amount delivered.
    function unwrap(address wrapper, uint256 amount, address to) external returns (uint256 innerOut);

    /// @notice Pull `innerAmount` of the inner token from msg.sender (already
    ///         approved, or `msg.value == innerAmount` when the inner is native)
    ///         and deliver the wrapped token to `to`. Returns the wrapped amount.
    function wrap(address wrapper, uint256 innerAmount, address to) external payable returns (uint256 wrappedOut);
}
