// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "./IWrapperAdapter.sol";
import {ISwapVenue} from "./ISwapVenue.sol";
import {ISwapRouter, Step, StepKind} from "./ISwapRouter.sol";
import {SafeMove} from "./SafeMove.sol";

/// @title InnerSwapRouter — executes an explicit wrapper-aware swap path
/// @notice Stateless except for the reentrancy guard: no owner, no upgrade
///         surface, no registry read, no balances kept between calls. The caller
///         supplies every step (adapter, wrapper, venue, nested path).
///
///         Accounting rules (the whole safety story):
///           - the router pulls the first step's input once, from msg.sender
///             (native input = msg.value);
///           - every step's output is MEASURED as a balance delta at the router
///             (ERC-20 balance or native balance), never taken from a return
///             value, and the measured amount is what the next step receives;
///           - a step that delivers less than its `minOut` reverts;
///           - after the last step every token the route touched must be back
///             at its pre-call balance (`ResidualBalance`): no dust is left;
///           - the final output is pushed to `recipient` and must clear the
///             route's `minOut`.
abstract contract InnerSwapRouter is ISwapRouter {
    using SafeMove for address;

    error Reentrancy();
    error EmptyPath();
    error AmountRequired();
    error BadDeadline(uint256 deadline);
    error StepFailed(uint256 index, bytes reason);
    error UnknownKind(uint256 index, uint8 kind);
    error StepUnderMinOut(uint256 index, uint256 minOut, uint256 got);
    error RouteUnderMinOut(uint256 minOut, uint256 got);
    error ResidualBalance(address token, uint256 expected, uint256 got);
    error NativeValueMismatch(uint256 expected, uint256 got);
    error WrapperCycle(address token);
    error EmptyAdapterSet();
    error NestedPathShape(uint256 index);

    uint256 private _entered;

    /// @notice Receives native ETH from unwrap/venue legs (the router never keeps it).
    receive() external payable {}

    modifier nonReentrant() {
        if (_entered == 1) revert Reentrancy();
        _entered = 1;
        _;
        _entered = 0;
    }

    /// @inheritdoc ISwapRouter
    function swapPath(
        address recipient,
        uint256 amountIn,
        Step[] calldata steps,
        uint256 minOut,
        uint256 deadline
    ) external payable nonReentrant returns (uint256 amountOut) {
        if (amountIn == 0) revert AmountRequired();
        if (deadline != 0 && block.timestamp > deadline) revert BadDeadline(deadline);
        if (steps.length == 0) revert EmptyPath();
        if (steps[0].tokenIn == address(0)) {
            if (msg.value != amountIn) revert NativeValueMismatch(amountIn, msg.value);
        } else if (msg.value != 0) {
            revert NativeValueMismatch(0, msg.value);
        }

        Step[] memory path = new Step[](steps.length);
        for (uint256 i = 0; i < steps.length; i++) path[i] = steps[i];

        address[] memory touched = _touched(path);
        // the native input is already in this contract's balance (msg.value), so
        // treat it as pulled: snapshot the native balance net of msg.value.
        uint256[] memory before = _snapshot(touched);
        if (path[0].tokenIn == address(0)) {
            for (uint256 i = 0; i < touched.length; i++) {
                if (touched[i] == address(0)) before[i] -= msg.value;
            }
        }

        address tokenIn = path[0].tokenIn;
        if (tokenIn != address(0)) tokenIn.pull(msg.sender, amountIn);

        uint256 amount = _runPath(path, amountIn);

        if (amount < minOut) revert RouteUnderMinOut(minOut, amount);
        // push the output FIRST: the router's own balance of every token named in
        // the path (including the output token and native) must then be back at
        // its pre-call value — that is the no-residue / no-dust rule.
        path[path.length - 1].tokenOut.push(recipient, amount);
        _assertNoResidue(touched, before);
        amountOut = amount;
    }

    /// @inheritdoc ISwapRouter
    function quotePath(Step[] calldata steps, uint256 amountIn) external view returns (uint256 amountOut) {
        if (steps.length == 0) return 0;
        Step[] memory path = new Step[](steps.length);
        for (uint256 i = 0; i < steps.length; i++) path[i] = steps[i];
        return _quote(path, amountIn);
    }

    /// @inheritdoc ISwapRouter
    function anchorOf(address token, IWrapperAdapter[] calldata adapters)
        external
        view
        returns (address[] memory chain)
    {
        if (adapters.length == 0) revert EmptyAdapterSet();
        // the walk is unbounded in depth; a visited list catches cycles
        address[] memory seen = new address[](64);
        uint256 n;
        address cur = token;
        while (true) {
            for (uint256 j = 0; j < n; j++) {
                if (seen[j] == cur) revert WrapperCycle(cur);
            }
            if (n == seen.length) {
                address[] memory bigger = new address[](seen.length * 2);
                for (uint256 j = 0; j < n; j++) bigger[j] = seen[j];
                seen = bigger;
            }
            seen[n++] = cur;

            address next;
            bool claimed;
            for (uint256 k = 0; k < adapters.length; k++) {
                if (adapters[k].claims(cur)) {
                    next = adapters[k].innerOf(cur);
                    claimed = true;
                    break;
                }
            }
            if (!claimed) break;
            cur = next;
        }
        chain = new address[](n);
        for (uint256 j = 0; j < n; j++) chain[j] = seen[j];
    }

    // ------------------------------------------------------------------ run

    function _runPath(Step[] memory steps, uint256 amount) private returns (uint256) {
        for (uint256 i = 0; i < steps.length; i++) {
            amount = _runStep(i, steps[i], amount);
        }
        return amount;
    }

    function _runStep(uint256 index, Step memory s, uint256 amount) private returns (uint256) {
        address out = s.tokenOut;
        uint256 beforeBal = out.balanceOf(address(this));

        if (s.kind == StepKind.UNWRAP) {
            s.tokenIn.approve(s.target, amount);
            IWrapperAdapter(s.target).unwrap(s.tokenIn, amount, address(this));
            s.tokenIn.revoke(s.target);
        } else if (s.kind == StepKind.WRAP) {
            if (s.tokenIn == address(0)) {
                IWrapperAdapter(s.target).wrap{value: amount}(s.tokenOut, amount, address(this));
            } else {
                s.tokenIn.approve(s.target, amount);
                IWrapperAdapter(s.target).wrap(s.tokenOut, amount, address(this));
                s.tokenIn.revoke(s.target);
            }
        } else if (s.kind == StepKind.VENUE) {
            if (s.tokenIn == address(0)) {
                ISwapVenue(s.target).swap{value: amount}(s.tokenIn, out, amount, s.minOut, address(this), s.data);
            } else {
                s.tokenIn.approve(s.target, amount);
                ISwapVenue(s.target).swap(s.tokenIn, out, amount, s.minOut, address(this), s.data);
                s.tokenIn.revoke(s.target);
            }
        } else if (s.kind == StepKind.INNER_SWAP) {
            Step[] memory nested = abi.decode(s.data, (Step[]));
            _checkNested(index, s, nested);
            amount = _runPath(nested, amount);
        } else {
            revert UnknownKind(index, s.kind);
        }

        uint256 got = out.balanceOf(address(this)) - beforeBal;
        if (got < s.minOut) revert StepUnderMinOut(index, s.minOut, got);
        return got;
    }

    function _checkNested(uint256 index, Step memory s, Step[] memory nested) private pure {
        if (nested.length == 0) revert NestedPathShape(index);
        if (nested[0].tokenIn != s.tokenIn) revert NestedPathShape(index);
        if (nested[nested.length - 1].tokenOut != s.tokenOut) revert NestedPathShape(index);
    }

    // ------------------------------------------------------------------ quote

    function _quote(Step[] memory steps, uint256 amount) private view returns (uint256) {
        for (uint256 i = 0; i < steps.length; i++) {
            Step memory s = steps[i];
            if (s.kind == StepKind.UNWRAP) {
                amount = IWrapperAdapter(s.target).previewUnwrap(s.tokenIn, amount);
            } else if (s.kind == StepKind.WRAP) {
                amount = IWrapperAdapter(s.target).previewWrap(s.tokenOut, amount);
            } else if (s.kind == StepKind.VENUE) {
                amount = ISwapVenue(s.target).quote(s.tokenIn, s.tokenOut, amount, s.data);
                if (amount == 0) return 0;
            } else if (s.kind == StepKind.INNER_SWAP) {
                Step[] memory nested = abi.decode(s.data, (Step[]));
                if (nested.length == 0) return 0;
                amount = _quote(nested, amount);
            } else {
                return 0;
            }
        }
        return amount;
    }

    // ------------------------------------------------------------------ residue

    /// @dev Every token named anywhere in the path (including nested paths),
    ///      deduplicated. Native (address(0)) is included: the router's ETH
    ///      balance must also be unchanged.
    function _touched(Step[] memory steps) private pure returns (address[] memory tokens) {
        address[] memory tmp = new address[](_leaves(steps) * 2);
        uint256 n = _collect(steps, tmp, 0);
        if (n == 0) return new address[](0);
        tokens = new address[](n);
        uint256 m = 0;
        for (uint256 i = 0; i < n; i++) {
            bool seen;
            for (uint256 j = 0; j < m; j++) {
                if (tokens[j] == tmp[i]) {
                    seen = true;
                    break;
                }
            }
            if (!seen) tokens[m++] = tmp[i];
        }
        assembly ("memory-safe") {
            mstore(tokens, m)
        }
    }

    function _leaves(Step[] memory steps) private pure returns (uint256 n) {
        for (uint256 i = 0; i < steps.length; i++) {
            n += 1;
            if (steps[i].kind == StepKind.INNER_SWAP) {
                Step[] memory nested = abi.decode(steps[i].data, (Step[]));
                n += _leaves(nested);
            }
        }
    }

    function _collect(Step[] memory steps, address[] memory tmp, uint256 n) private pure returns (uint256) {
        for (uint256 i = 0; i < steps.length; i++) {
            tmp[n++] = steps[i].tokenIn;
            tmp[n++] = steps[i].tokenOut;
            if (steps[i].kind == StepKind.INNER_SWAP) {
                Step[] memory nested = abi.decode(steps[i].data, (Step[]));
                n = _collect(nested, tmp, n);
            }
        }
        return n;
    }

    function _snapshot(address[] memory tokens) private view returns (uint256[] memory bals) {
        bals = new uint256[](tokens.length);
        for (uint256 i = 0; i < tokens.length; i++) bals[i] = tokens[i].balanceOf(address(this));
    }

    function _assertNoResidue(address[] memory tokens, uint256[] memory before) private view {
        for (uint256 i = 0; i < tokens.length; i++) {
            uint256 nowBal = tokens[i].balanceOf(address(this));
            if (nowBal != before[i]) revert ResidualBalance(tokens[i], before[i], nowBal);
        }
    }
}
