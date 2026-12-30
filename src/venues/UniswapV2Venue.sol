// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISwapVenue} from "../ISwapVenue.sol";
import {SafeMove} from "../SafeMove.sol";

interface IUniswapV2Router {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory amounts);
}

/// @title UniswapV2Venue — any UniswapV2-style router
/// @notice `data` = `abi.encode(address[] path)` (tokenIn … tokenOut) or empty
///         (a direct tokenIn→tokenOut hop). Native is not supported by V2
///         routers (they use WETH); the path's tokens must be ERC-20s.
contract UniswapV2Venue is ISwapVenue {
    using SafeMove for address;

    IUniswapV2Router public immutable router;

    error NativeNotSupported();
    error BadPath();
    error SwapFailed();

    constructor(IUniswapV2Router router_) {
        router = router_;
    }

    function name() external pure returns (string memory) {
        return "univ2";
    }

    function _path(address tokenIn, address tokenOut, bytes calldata data) private pure returns (address[] memory path) {
        if (data.length == 0) {
            path = new address[](2);
            path[0] = tokenIn;
            path[1] = tokenOut;
            return path;
        }
        path = abi.decode(data, (address[]));
        if (path.length < 2 || path[0] != tokenIn || path[path.length - 1] != tokenOut) revert BadPath();
    }

    function quote(address tokenIn, address tokenOut, uint256 amountIn, bytes calldata data)
        external
        view
        returns (uint256 amountOut)
    {
        if (tokenIn == address(0) || tokenOut == address(0)) return 0;
        address[] memory path = _path(tokenIn, tokenOut, data);
        uint256[] memory amounts = router.getAmountsOut(amountIn, path);
        amountOut = amounts[amounts.length - 1];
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
        address[] memory path = _path(tokenIn, tokenOut, data);

        tokenIn.pull(msg.sender, amountIn);
        tokenIn.approve(address(router), amountIn);
        uint256[] memory amounts =
            router.swapExactTokensForTokens(amountIn, minOut, path, to, block.timestamp + 300);
        tokenIn.revoke(address(router));
        amountOut = amounts[amounts.length - 1];
    }
}
