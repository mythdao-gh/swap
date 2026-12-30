// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title CodeScan — capability detection on deployed bytecode
/// @notice Adapters use `hasSelector` to decide which shape a wrapper has
///         (`wrap`/`unwrap`, OZ `depositFor`/`withdrawTo`, `widthdraw` vs
///         `withdraw`, ERC-4626 `previewRedeem`, ...). It is a discovery
///         heuristic only: the executor names its adapter explicitly and never
///         relies on a probe.
library CodeScan {
    /// @notice Whether `target` has code containing `selector` bytes.
    function hasSelector(address target, bytes4 selector) internal view returns (bool) {
        bytes memory code = target.code;
        uint256 n = code.length;
        if (n < 4) return false;
        uint256 last = n - 4;
        for (uint256 i = 0; i <= last; i++) {
            if (
                code[i] == selector[0] && code[i + 1] == selector[1] && code[i + 2] == selector[2]
                    && code[i + 3] == selector[3]
            ) return true;
        }
        return false;
    }

    /// @notice Whether a view `underlying()` answers with an address (non-zero).
    function hasUnderlying(address target) internal view returns (bool ok, address underlying) {
        (bool success, bytes memory ret) = target.staticcall(abi.encodeWithSignature("underlying()"));
        if (!success || ret.length < 32) return (false, address(0));
        return (true, abi.decode(ret, (address)));
    }

    /// @notice Whether a view `asset()` answers with an address.
    function hasAsset(address target) internal view returns (bool ok, address asset) {
        (bool success, bytes memory ret) = target.staticcall(abi.encodeWithSignature("asset()"));
        if (!success || ret.length < 32) return (false, address(0));
        return (true, abi.decode(ret, (address)));
    }
}
