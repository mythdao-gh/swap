// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "../IWrapperAdapter.sol";
import {SafeMove} from "../SafeMove.sol";
import {CodeScan} from "../libraries/CodeScan.sol";

/// @title Erc4626Adapter — vault shares ↔ the vault's asset
/// @notice Claims an ERC-4626 vault (`asset()` + `deposit(uint256,address)` +
///         `redeem(uint256,address,address)`). The rate is the vault's own share
///         price: `previewRedeem` for unwrap, `previewDeposit` for wrap, with
///         `convertToAssets`/`convertToShares` as the fallback. Rounding floors on
///         redeem, matching what `redeem` actually pays.
contract Erc4626Adapter is IWrapperAdapter {
    using SafeMove for address;

    error WrongWrapper(address wrapper);
    error NotErc4626(address wrapper);
    error UnwrapFailed(address vault);
    error WrapFailed(address vault);

    function claims(address wrapper) external view returns (bool) {
        if (wrapper.code.length == 0) return false;
        (bool okA, address asset) = CodeScan.hasAsset(wrapper);
        if (!okA || asset == address(0)) return false;
        return CodeScan.hasSelector(wrapper, bytes4(keccak256("redeem(uint256,address,address)")))
            && CodeScan.hasSelector(wrapper, bytes4(keccak256("deposit(uint256,address)")))
            && CodeScan.hasSelector(wrapper, bytes4(keccak256("previewRedeem(uint256)")))
            && CodeScan.hasSelector(wrapper, bytes4(keccak256("previewDeposit(uint256)")));
    }

    function innerOf(address vault) external view returns (address asset) {
        (bool ok, address asset_) = CodeScan.hasAsset(vault);
        if (!ok || asset_ == address(0)) revert NotErc4626(vault);
        asset = asset_;
    }

    function previewUnwrap(address vault, uint256 shares) external view returns (uint256 assets) {
        if (shares == 0) return 0;
        (bool ok, bytes memory ret) = vault.staticcall(abi.encodeWithSignature("previewRedeem(uint256)", shares));
        if (!ok || ret.length < 32) {
            (ok, ret) = vault.staticcall(abi.encodeWithSignature("convertToAssets(uint256)", shares));
            if (!ok || ret.length < 32) revert NotErc4626(vault);
        }
        assets = abi.decode(ret, (uint256));
    }

    function previewWrap(address vault, uint256 assets) external view returns (uint256 shares) {
        if (assets == 0) return 0;
        (bool ok, bytes memory ret) = vault.staticcall(abi.encodeWithSignature("previewDeposit(uint256)", assets));
        if (!ok || ret.length < 32) {
            (ok, ret) = vault.staticcall(abi.encodeWithSignature("convertToShares(uint256)", assets));
            if (!ok || ret.length < 32) revert NotErc4626(vault);
        }
        shares = abi.decode(ret, (uint256));
    }

    function unwrap(address vault, uint256 shares, address to) external returns (uint256 innerOut) {
        (bool ok, address asset) = CodeScan.hasAsset(vault);
        if (!ok || asset == address(0)) revert NotErc4626(vault);
        vault.pull(msg.sender, shares);

        uint256 before_ = asset.balanceOf(address(this));
        (bool success,) =
            vault.call(abi.encodeWithSignature("redeem(uint256,address,address)", shares, address(this), address(this)));
        if (!success) revert UnwrapFailed(vault);
        innerOut = asset.balanceOf(address(this)) - before_;
        asset.push(to, innerOut);
    }

    function wrap(address vault, uint256 assets, address to) external payable returns (uint256 wrappedOut) {
        (bool ok, address asset) = CodeScan.hasAsset(vault);
        if (!ok || asset == address(0)) revert NotErc4626(vault);
        if (msg.value != 0) revert WrapFailed(vault);
        asset.pull(msg.sender, assets);

        uint256 before_ = vault.balanceOf(address(this));
        asset.approve(vault, assets);
        (bool success,) = vault.call(abi.encodeWithSignature("deposit(uint256,address)", assets, address(this)));
        if (!success) revert WrapFailed(vault);
        asset.revoke(vault);
        wrappedOut = vault.balanceOf(address(this)) - before_;
        vault.push(to, wrappedOut);
    }
}
