// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "../IWrapperAdapter.sol";
import {SafeMove} from "../SafeMove.sol";

/// @title WethAdapter — WETH ↔ native ETH (the native anchor)
/// @notice Claims exactly the configured WETH address. Inner is `address(0)`
///         (native ETH). 1:1 both ways; the executor still measures deltas.
interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
    function balanceOf(address) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract WethAdapter is IWrapperAdapter {
    using SafeMove for address;

    error WrongWrapper(address wrapper);
    error ValueMismatch(uint256 expected, uint256 got);

    address public immutable weth;

    constructor(address weth_) {
        weth = weth_;
    }

    function claims(address wrapper) external view returns (bool) {
        return wrapper == weth && weth.code.length != 0;
    }

    function innerOf(address wrapper) external view returns (address) {
        if (wrapper != weth) revert WrongWrapper(wrapper);
        return address(0);
    }

    function previewUnwrap(address, uint256 amount) external pure returns (uint256) {
        return amount;
    }

    function previewWrap(address, uint256 innerAmount) external pure returns (uint256) {
        return innerAmount;
    }

    /// @notice Pull `amount` WETH from the router (approved), unwrap to native,
    ///         and send the native to `to`.
    function unwrap(address wrapper, uint256 amount, address to) external returns (uint256 innerOut) {
        if (wrapper != weth) revert WrongWrapper(wrapper);
        weth.pull(msg.sender, amount);
        uint256 before_ = address(this).balance;
        IWETH9(weth).withdraw(amount);
        innerOut = address(this).balance - before_;
        address(0).push(to, innerOut);
    }

    /// @notice Wrap `msg.value` (`innerAmount`) native into WETH and send it to `to`.
    function wrap(address wrapper, uint256 innerAmount, address to) external payable returns (uint256 wrappedOut) {
        if (wrapper != weth) revert WrongWrapper(wrapper);
        if (msg.value != innerAmount) revert ValueMismatch(innerAmount, msg.value);
        uint256 before_ = weth.balanceOf(address(this));
        IWETH9(weth).deposit{value: innerAmount}();
        wrappedOut = weth.balanceOf(address(this)) - before_;
        weth.push(to, wrappedOut);
    }

    receive() external payable {}
}
