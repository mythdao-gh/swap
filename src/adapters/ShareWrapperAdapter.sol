// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "../IWrapperAdapter.sol";
import {SafeMove} from "../SafeMove.sol";
import {CodeScan} from "../libraries/CodeScan.sol";

/// @title ShareWrapperAdapter — named-inner basket share wrappers
/// @notice `sc.Token` and `sc.ModularTokenCore` are **basket** share wrappers: a
///         share redeems into any deposited asset at the current ratio, so there
///         is no single `underlying()`. An instance of this adapter is therefore
///         bound to ONE (wrapper, inner) pair the caller declares; nothing guesses
///         a basket's anchor.
///
///         Share math is the wrapper's own:
///           - `sc.Token`:   redeem `fromThis(token, shares) = shares * balanceOf(token) / totalSupply`;
///                           deposit `toThis(token, amount) = amount * totalSupply / balanceOf(token)`,
///                           minus the deposit fee `gross >> margin[token]`;
///           - `ModularTokenCore`: `withdraw(asset, shares, to)` / `deposit(asset, amount, to, src)`,
///                           the same ratio with `managedAssets(asset)` (idle + positions).
///
///         `style`: 0 = `sc.Token` (`widthdraw`/`deposit`), 1 = `ModularTokenCore`
///         (`withdraw`/`deposit`). Both are detected from bytecode when `claims` runs.
contract ShareWrapperAdapter is IWrapperAdapter {
    using SafeMove for address;

    uint8 public constant STYLE_SC_TOKEN = 0;
    uint8 public constant STYLE_MODULAR_CORE = 1;

    address public immutable wrapper;
    address public immutable inner;
    uint8 public immutable style;

    error WrongWrapper(address wrapper);
    error WrongInner(address inner);
    error StyleNotAllowed(uint8 style);
    error RedeemFailed();
    error DepositFailed();
    error NotShareWrapper(address wrapper);

    constructor(address wrapper_, address inner_, uint8 style_) {
        if (wrapper_ == address(0) || inner_ == address(0)) revert WrongWrapper(wrapper_);
        if (style_ > 1) revert StyleNotAllowed(style_);
        wrapper = wrapper_;
        inner = inner_;
        style = style_;
    }

    /// @notice Claims only its own (wrapper, inner) pair: a basket is never
    ///         auto-claimed by a different adapter instance.
    function claims(address w) external view returns (bool) {
        if (w != wrapper) return false;
        if (style == STYLE_SC_TOKEN) {
            return CodeScan.hasSelector(w, bytes4(keccak256("widthdraw(address,uint256,address)")))
                && CodeScan.hasSelector(w, bytes4(keccak256("deposit(address,uint256,address,address)")));
        }
        return CodeScan.hasSelector(w, bytes4(keccak256("withdraw(address,uint256,address)")))
            && CodeScan.hasSelector(w, bytes4(keccak256("deposit(address,uint256,address,address)")));
    }

    function innerOf(address w) external view returns (address) {
        if (w != wrapper) revert WrongWrapper(w);
        return inner;
    }

    // ------------------------------------------------------------------ views

    function previewUnwrap(address w, uint256 shares) public view returns (uint256 assets) {
        if (w != wrapper) revert WrongWrapper(w);
        if (shares == 0) return 0;
        uint256 backing = _backing();
        uint256 supply = _supply();
        if (supply == 0) return 0;
        assets = (shares * backing) / supply;
    }

    function previewWrap(address w, uint256 assets) public view returns (uint256 shares) {
        if (w != wrapper) revert WrongWrapper(w);
        if (assets == 0) return 0;
        uint256 supply = _supply();
        uint256 backing = _backing();
        if (backing == 0) return 0;
        uint256 gross = (assets * supply) / backing;
        if (style == STYLE_SC_TOKEN) {
            uint256 feeBits = _margin();
            if (feeBits != 0) gross -= gross >> feeBits;
        }
        shares = gross;
    }

    // ------------------------------------------------------------------ moves

    function unwrap(address w, uint256 shares, address to) external returns (uint256 innerOut) {
        if (w != wrapper) revert WrongWrapper(w);
        w.pull(msg.sender, shares);
        uint256 before_ = inner.balanceOf(address(this));
        if (style == STYLE_SC_TOKEN) {
            (bool ok,) = w.call(abi.encodeWithSignature("widthdraw(address,uint256,address)", inner, shares, address(this)));
            if (!ok) revert RedeemFailed();
        } else {
            (bool ok,) = w.call(abi.encodeWithSignature("withdraw(address,uint256,address)", inner, shares, address(this)));
            if (!ok) revert RedeemFailed();
        }
        innerOut = inner.balanceOf(address(this)) - before_;
        inner.push(to, innerOut);
    }

    function wrap(address w, uint256 assets, address to) external payable returns (uint256 wrappedOut) {
        if (w != wrapper) revert WrongWrapper(w);
        if (msg.value != 0) revert DepositFailed();
        inner.pull(msg.sender, assets);
        uint256 before_ = w.balanceOf(address(this));
        inner.approve(w, assets);
        (bool ok,) = w.call(
            abi.encodeWithSignature("deposit(address,uint256,address,address)", inner, assets, address(this), address(this))
        );
        if (!ok) revert DepositFailed();
        inner.revoke(w);
        wrappedOut = w.balanceOf(address(this)) - before_;
        w.push(to, wrappedOut);
    }

    // ------------------------------------------------------------------ internals

    function _backing() private view returns (uint256) {
        if (style == STYLE_SC_TOKEN) return inner.balanceOf(wrapper);
        (bool ok, bytes memory ret) = wrapper.staticcall(abi.encodeWithSignature("managedAssets(address)", inner));
        if (!ok || ret.length < 32) return inner.balanceOf(wrapper);
        return abi.decode(ret, (uint256));
    }

    function _supply() private view returns (uint256) {
        (bool ok, bytes memory ret) = wrapper.staticcall(abi.encodeWithSignature("totalSupply()"));
        if (!ok || ret.length < 32) return 0;
        return abi.decode(ret, (uint256));
    }

    function _margin() private view returns (uint256) {
        (bool ok, bytes memory ret) = wrapper.staticcall(abi.encodeWithSignature("margin(address)", inner));
        if (!ok || ret.length < 32) return 0;
        return abi.decode(ret, (uint256));
    }
}
