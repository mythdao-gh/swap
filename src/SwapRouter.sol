// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {InnerSwapRouter} from "./InnerSwapRouter.sol";

/// @title SwapRouter — the deployable router
/// @notice `InnerSwapRouter` with a concrete constructor: the router has NO
///         owner, NO admin, NO upgrade surface and NO registry reference. State:
///         one reentrancy flag (transient within a call). It can never be
///         upgraded and holds no funds between calls.
contract SwapRouter is InnerSwapRouter {}
