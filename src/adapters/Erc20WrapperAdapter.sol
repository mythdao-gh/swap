// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "../IWrapperAdapter.sol";
import {SafeMove} from "../SafeMove.sol";
import {CodeScan} from "../libraries/CodeScan.sol";

/// @title Erc20WrapperAdapter — the generic 1:1 wrapper adapter
/// @notice Covers, without touching the wrappers:
///           - `FakeableERC20` (`underlying()` + `wrap(uint)`/`unwrap(uint)`):
///             `unwrap` burns REAL only and pays `amount` from the vault, so the
///             wrapped amount is exactly `amount`; any `fake` balance the caller
///             holds is not part of the swap (it stays with the caller);
///           - OZ `ERC20Wrapper` (`underlying()` + `depositFor(address,uint)` /
///             `withdrawTo(address,uint)`), where the entry points take the
///             recipient rather than pulling from msg.sender.
///
///         `unwrap` pulls the wrapper from the ROUTER (the router already holds
///         it and approved this adapter), unwraps, and sends the inner to `to`.
///         `wrap` pulls the inner from the router, wraps, and sends the wrapper
///         to `to`.
contract Erc20WrapperAdapter is IWrapperAdapter {
    using SafeMove for address;

    /// 0 = FakeableERC20-style (`wrap`/`unwrap`), 1 = OZ `ERC20Wrapper`-style
    /// (`depositFor`/`withdrawTo`).
    uint8 public immutable style;

    uint8 private constant STYLE_WRAP_UNWRAP = 0;
    uint8 private constant STYLE_DEPOSIT_WITHDRAW = 1;

    error WrongWrapper(address wrapper);
    error StyleNotAllowed(uint8 style);
    error UnwrapFailed(address wrapper);
    error WrapFailed(address wrapper);

    constructor(uint8 style_) {
        if (style_ > 1) revert StyleNotAllowed(style_);
        style = style_;
    }

    /// @notice Claims `wrapper` when it is an ERC-20 with an `underlying()` and
    ///         the entry points this adapter's `style` drives.
    function claims(address wrapper) external view returns (bool) {
        if (wrapper.code.length == 0) return false;
        (bool ok, address inner) = CodeScan.hasUnderlying(wrapper);
        if (!ok || inner == address(0)) return false;
        if (style == STYLE_WRAP_UNWRAP) {
            return CodeScan.hasSelector(wrapper, bytes4(keccak256("wrap(uint256)")))
                && CodeScan.hasSelector(wrapper, bytes4(keccak256("unwrap(uint256)")));
        }
        return CodeScan.hasSelector(wrapper, bytes4(keccak256("depositFor(address,uint256)")))
            && CodeScan.hasSelector(wrapper, bytes4(keccak256("withdrawTo(address,uint256)")));
    }

    function innerOf(address wrapper) external view returns (address inner) {
        (bool ok, address underlying) = CodeScan.hasUnderlying(wrapper);
        if (!ok || underlying == address(0)) revert WrongWrapper(wrapper);
        inner = underlying;
    }

    /// @notice 1:1 (the vault pays exactly what it was asked to burn). A wrapper
    ///         with a fee would report its own rate; these shapes are 1:1.
    function previewUnwrap(address, uint256 amount) external pure returns (uint256) {
        return amount;
    }

    function previewWrap(address, uint256 innerAmount) external pure returns (uint256) {
        return innerAmount;
    }

    function unwrap(address wrapper, uint256 amount, address to) external returns (uint256 innerOut) {
        (bool ok, address inner) = CodeScan.hasUnderlying(wrapper);
        if (!ok || inner == address(0)) revert WrongWrapper(wrapper);
        wrapper.pull(msg.sender, amount);

        uint256 before_ = inner.balanceOf(address(this));
        if (style == STYLE_WRAP_UNWRAP) {
            (bool success,) = wrapper.call(abi.encodeWithSignature("unwrap(uint256)", amount));
            if (!success) revert UnwrapFailed(wrapper);
        } else {
            (bool success,) = wrapper.call(abi.encodeWithSignature("withdrawTo(address,uint256)", address(this), amount));
            if (!success) revert UnwrapFailed(wrapper);
        }
        innerOut = inner.balanceOf(address(this)) - before_;
        inner.push(to, innerOut);
    }

    function wrap(address wrapper, uint256 innerAmount, address to) external payable returns (uint256 wrappedOut) {
        (bool ok, address inner) = CodeScan.hasUnderlying(wrapper);
        if (!ok || inner == address(0)) revert WrongWrapper(wrapper);
        if (msg.value != 0) revert WrapFailed(wrapper);

        // Pull from the router and wrap what actually ARRIVED: a fee-on-transfer
        // inner delivers less than `innerAmount`, and the wrapper mints against
        // what it receives.
        uint256 innerBefore = inner.balanceOf(address(this));
        inner.pull(msg.sender, innerAmount);
        uint256 received = inner.balanceOf(address(this)) - innerBefore;

        uint256 before_ = wrapper.balanceOf(address(this));
        if (style == STYLE_WRAP_UNWRAP) {
            inner.approve(wrapper, received);
            (bool success,) = wrapper.call(abi.encodeWithSignature("wrap(uint256)", received));
            if (!success) revert WrapFailed(wrapper);
            inner.revoke(wrapper);
        } else {
            inner.approve(wrapper, received);
            (bool success,) = wrapper.call(abi.encodeWithSignature("depositFor(address,uint256)", address(this), received));
            if (!success) revert WrapFailed(wrapper);
            inner.revoke(wrapper);
        }
        wrappedOut = wrapper.balanceOf(address(this)) - before_;
        wrapper.push(to, wrappedOut);
    }
}
