// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISwapVenue} from "../ISwapVenue.sol";
import {SafeMove} from "../SafeMove.sol";

interface IUniswapV3SwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut);
}

/// @title UniswapV3Venue — the SwapRouter shape `UniswapFeeRelay` already uses
/// @notice `data` = `abi.encode(uint24 fee, address[] hopPath)` where the path
///         may be empty for a single hop. v3 pools use WETH, not native, so the
///         router's native anchor is represented by WETH here.
/// @dev `quote` uses the v3 Quoter, whose functions compute by reverting. A
///      staticcall cannot capture that, so this adapter returns 0 from `quote`
///      (the honest answer: no on-chain view quote); the caller supplies its
///      `minOut` from an off-chain quoter. The executor measures the real delta.
contract UniswapV3Venue is ISwapVenue {
    using SafeMove for address;

    IUniswapV3SwapRouter public immutable router;

    error NativeNotSupported();
    error BadData();

    constructor(IUniswapV3SwapRouter router_) {
        router = router_;
    }

    function name() external pure returns (string memory) {
        return "univ3";
    }

    /// @notice No on-chain view quote for v3 (the Quoter reverts to compute).
    function quote(address, address, uint256, bytes calldata) external pure returns (uint256) {
        return 0;
    }

    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minOut,
        address to,
        bytes calldata data
    ) external payable returns (uint256 amountOut) {
        if (tokenIn == address(0) || tokenOut == address(0)) revert NativeNotSupported();
        if (msg.value != 0) revert NativeNotSupported();
        if (data.length == 0) revert BadData();
        (uint24 fee,) = abi.decode(data, (uint24, address[]));

        tokenIn.pull(msg.sender, amountIn);
        tokenIn.approve(address(router), amountIn);
        amountOut = router.exactInputSingle(
            IUniswapV3SwapRouter.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                fee: fee,
                recipient: to,
                amountIn: amountIn,
                amountOutMinimum: minOut,
                sqrtPriceLimitX96: 0
            })
        );
        tokenIn.revoke(address(router));
    }
}
