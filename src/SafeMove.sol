// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title SafeMove — token movement helpers that tolerate non-standard ERC-20s
/// @notice Native ETH is `address(0)` throughout. Every ERC-20 call tolerates a
///         missing return value (USDT-style) and a `false` return.
library SafeMove {
    error BalanceReadFailed(address token);
    error TransferFailed(address token);
    error TransferFromFailed(address token);
    error ApproveFailed(address token);
    error EthSendFailed();
    error InsufficientAllowance(address token, address spender, uint256 have, uint256 want);

    /// @notice `balanceOf` for an ERC-20, or the native balance for `address(0)`.
    function balanceOf(address token, address who) internal view returns (uint256 bal) {
        if (token == address(0)) return who.balance;
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(0x70a08231, who));
        if (!ok || ret.length < 32) revert BalanceReadFailed(token);
        bal = abi.decode(ret, (uint256));
    }

    /// @notice `transferFrom(from, address(this), amount)`.
    function pull(address token, address from, uint256 amount) internal {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0x23b872dd, from, address(this), amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFromFailed(token);
    }

    /// @notice `transfer(to, amount)` — or a native send when `token == address(0)`.
    function push(address token, address to, uint256 amount) internal {
        if (token == address(0)) {
            (bool ok,) = to.call{value: amount}("");
            if (!ok) revert EthSendFailed();
            return;
        }
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed(token);
    }

    /// @notice Read an ERC-20 allowance (raw call; used only to decide whether a
    ///         reset-to-zero is needed before a new approval).
    function allowance(address token, address spender) internal view returns (uint256 allowed) {
        if (token == address(0)) return 0;
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(0xdd62ed3e, address(this), spender));
        if (!ok || ret.length < 32) return 0;
        allowed = abi.decode(ret, (uint256));
    }

    /// @notice Approve exactly `amount`, resetting to zero first when a stale
    ///         allowance is present (required by USDT-style tokens).
    function approve(address token, address spender, uint256 amount) internal {
        if (token == address(0)) return;
        if (allowance(token, spender) != 0) _approve(token, spender, 0);
        _approve(token, spender, amount);
    }

    /// @notice Set the allowance back to zero after a call that consumed it.
    function revoke(address token, address spender) internal {
        if (token == address(0)) return;
        if (allowance(token, spender) != 0) _approve(token, spender, 0);
    }

    function _approve(address token, address spender, uint256 amount) private {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0x095ea7b3, spender, amount));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert ApproveFailed(token);
    }
}
