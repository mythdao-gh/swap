// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISwapVenue} from "../ISwapVenue.sol";
import {SafeMove} from "../SafeMove.sol";

/// @dev v4 `PoolKey`: both currencies sorted numerically; native ETH is
///      `address(0)` (and therefore always `currency0`).
struct PoolKey {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
}

/// @notice The v4-core surface (a local subset so this package needs no v4 import).
interface IPoolManager {
    struct SwapParams {
        bool zeroForOne;
        int256 amountSpecified;
        uint160 sqrtPriceLimitX96;
    }

    function unlock(bytes calldata data) external returns (bytes memory);
    function swap(PoolKey memory key, SwapParams memory params, bytes calldata hookData)
        external
        returns (int256 balanceDelta);
    function sync(address currency) external;
    function settle() external payable returns (uint256 paid);
    function take(address currency, address to, uint256 amount) external;
}

interface IUnlockCallback {
    function unlockCallback(bytes calldata data) external returns (bytes memory);
}

/// @title UniswapV4Venue — swap through the canonical v4 PoolManager
/// @notice Flash accounting: the PoolManager is unlocked per swap and the
///         adapter is called back; inside the callback it swaps, settles the
///         currency it owes (`sync` then transfer then `settle`, or
///         `settle{value: …}` for native), and `take`s the output to `to`.
///
///         `data` = `abi.encode(PoolKey key, bytes hookData, uint160 sqrtPriceLimitX96)`
///         (`sqrtPriceLimitX96 == 0` means the direction's default bound).
///         The caller supplies the `PoolKey` (v4 has no factory to enumerate
///         pools; `hooks` is part of the caller's trust boundary). Native ETH is
///         `address(0)`.
///
///         `quote` returns 0: v4's Quoter computes by reverting, so there is no
///         on-chain view quote. The caller supplies `minOut` off-chain; the
///         executor measures the delivered balance delta regardless.
contract UniswapV4Venue is ISwapVenue, IUnlockCallback {
    using SafeMove for address;

    /// @dev TickMath bounds (v4-core TickMath.MIN_SQRT_PRICE / MAX_SQRT_PRICE).
    uint160 internal constant MIN_SQRT_PRICE = 4295128739;
    uint160 internal constant MAX_SQRT_PRICE = 1461446703485210103287273052203988822378723970342;

    IPoolManager public immutable poolManager;

    error NotPoolManager();
    error NativeMismatch();
    error BadData();
    error SwapUnderMinOut(uint256 minOut, uint256 got);

    constructor(IPoolManager poolManager_) {
        poolManager = poolManager_;
    }

    function name() external pure returns (string memory) {
        return "univ4";
    }

    /// @notice No on-chain view quote for v4 (the Quoter reverts to compute).
    function quote(address, address, uint256, bytes calldata) external pure returns (uint256) {
        return 0;
    }

    struct CallbackData {
        PoolKey key;
        bytes hookData;
        uint160 sqrtPriceLimitX96;
        uint256 amountIn;
        bool zeroForOne;
        address to;
    }

    function swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minOut,
        address to,
        bytes calldata data
    ) external payable returns (uint256 amountOut) {
        if (data.length == 0) revert BadData();
        (PoolKey memory key, bytes memory hookData, uint160 limit) = abi.decode(data, (PoolKey, bytes, uint160));

        bool zeroForOne;
        if (tokenIn == key.currency0 && tokenOut == key.currency1) zeroForOne = true;
        else if (tokenIn == key.currency1 && tokenOut == key.currency0) zeroForOne = false;
        else revert BadData();

        if (limit == 0) limit = zeroForOne ? MIN_SQRT_PRICE + 1 : MAX_SQRT_PRICE - 1;

        if (tokenIn == address(0)) {
            if (msg.value != amountIn) revert NativeMismatch();
        } else {
            if (msg.value != 0) revert NativeMismatch();
            tokenIn.pull(msg.sender, amountIn);
        }

        bytes memory out = poolManager.unlock(
            abi.encode(CallbackData(key, hookData, limit, amountIn, zeroForOne, to))
        );
        amountOut = abi.decode(out, (uint256));
        if (amountOut < minOut) revert SwapUnderMinOut(minOut, amountOut);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        CallbackData memory cb = abi.decode(data, (CallbackData));
        PoolKey memory key = cb.key;

        int256 delta = poolManager.swap(
            key,
            IPoolManager.SwapParams({
                zeroForOne: cb.zeroForOne,
                amountSpecified: -int256(cb.amountIn),
                sqrtPriceLimitX96: cb.sqrtPriceLimitX96
            }),
            cb.hookData
        );
        int128 d0 = int128(delta >> 128);
        int128 d1 = int128(delta);

        // resolve each currency: negative = owed to the PoolManager (settle),
        // positive = owed to us (take)
        if (d0 < 0) _settle(key.currency0, uint256(uint128(-d0)));
        else if (d0 > 0) poolManager.take(key.currency0, cb.to, uint256(uint128(d0)));
        if (d1 < 0) _settle(key.currency1, uint256(uint128(-d1)));
        else if (d1 > 0) poolManager.take(key.currency1, cb.to, uint256(uint128(d1)));

        // the output delta is the positive side; the input delta is the negative side
        uint256 amountOut =
            cb.zeroForOne ? (d1 > 0 ? uint256(uint128(d1)) : 0) : (d0 > 0 ? uint256(uint128(d0)) : 0);
        return abi.encode(amountOut);
    }

    function _settle(address currency, uint256 amount) private {
        if (currency == address(0)) {
            poolManager.settle{value: amount}();
        } else {
            poolManager.sync(currency);
            currency.push(address(poolManager), amount);
            poolManager.settle();
        }
    }

    receive() external payable {}
}
