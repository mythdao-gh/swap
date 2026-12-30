// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "./IWrapperAdapter.sol";

interface IWrapperAdapterRegistry {
    function setWrapperAdapter(address wrapper, IWrapperAdapter adapter) external;
    function wrapperAdapterOf(address wrapper) external view returns (IWrapperAdapter);
    function wrapperCount() external view returns (uint256);
    function wrapperAt(uint256 index) external view returns (address);
}

/// @title WrapperRegistry — permissionless wrapper → adapter *discovery* metadata
/// @notice ADVISORY ONLY. The swap executor (`InnerSwapRouter`) never reads this
///         contract: every `Step` names its adapter explicitly, so a captured or
///         stale registry can never redirect a caller's funds. The registry exists
///         for quotes, UI and off-chain planning: "which adapter claims this
///         wrapper, and what is its inner".
///
///         Anyone may register (the records are claims, not authority): a wrong
///         record misleads only a planner that trusted it, and the executor still
///         measures every delta. `wrapperAt` lets a UI enumerate the known wrappers.
contract WrapperRegistry is IWrapperAdapterRegistry {
    error ZeroAddress();

    mapping(address wrapper => IWrapperAdapter adapter) private _adapters;
    address[] private _wrappers;

    function setWrapperAdapter(address wrapper, IWrapperAdapter adapter) external {
        if (wrapper == address(0)) revert ZeroAddress();
        if (address(_adapters[wrapper]) == address(0)) _wrappers.push(wrapper);
        _adapters[wrapper] = adapter;
    }

    function wrapperAdapterOf(address wrapper) external view returns (IWrapperAdapter) {
        return _adapters[wrapper];
    }

    function wrapperCount() external view returns (uint256) {
        return _wrappers.length;
    }

    function wrapperAt(uint256 index) external view returns (address) {
        return _wrappers[index];
    }

    /// @notice Convenience for planners: the adapter's `innerOf` when one is
    ///         registered, else `address(0)`.
    function innerOf(address wrapper) external view returns (address) {
        IWrapperAdapter a = _adapters[wrapper];
        if (address(a) == address(0)) return address(0);
        if (!a.claims(wrapper)) return address(0);
        return a.innerOf(wrapper);
    }
}
