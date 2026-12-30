// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {SwapRouter} from "../src/SwapRouter.sol";
import {Step, StepKind} from "../src/ISwapRouter.sol";
import {UniswapV2Venue, IUniswapV2Router} from "../src/venues/UniswapV2Venue.sol";
import {UniswapV3Venue, IUniswapV3SwapRouter} from "../src/venues/UniswapV3Venue.sol";
import {UniswapV4Venue, PoolKey, IPoolManager} from "../src/venues/UniswapV4Venue.sol";
import {Erc20WrapperAdapter} from "../src/adapters/Erc20WrapperAdapter.sol";
import {MockToken, MockWrapper} from "./mocks/MockTokens.sol";

/// @notice A UniswapV2-router stand-in (constant price, path-based).
contract MockV2Router {
    uint256 public num = 2;
    uint256 public den = 1;

    function setPrice(uint256 n, uint256 d) external {
        num = n;
        den = d;
    }

    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory amounts) {
        amounts = new uint256[](path.length);
        amounts[0] = amountIn;
        for (uint256 i = 1; i < path.length; i++) {
            amounts[i] = (amounts[i - 1] * num) / den;
        }
    }

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256
    ) external returns (uint256[] memory amounts) {
        amounts = this.getAmountsOut(amountIn, path);
        uint256 out = amounts[amounts.length - 1];
        require(out >= amountOutMin, "min");
        // pull in, push out
        (bool ok,) = path[0].call(abi.encodeWithSignature("transferFrom(address,address,uint256)", msg.sender, address(this), amountIn));
        require(ok, "pull");
        (bool ok2,) = path[path.length - 1].call(abi.encodeWithSignature("transfer(address,uint256)", to, out));
        require(ok2, "push");
    }

    /// @notice fee liquidity
    function seed(address token, uint256 amount) external {
        MockToken(token).mint(address(this), amount);
    }
}

/// @notice A UniswapV3 SwapRouter stand-in.
contract MockV3Router {
    uint256 public num = 4;
    uint256 public den = 1;
    uint256 public lastFee;

    function setPrice(uint256 n, uint256 d) external {
        num = n;
        den = d;
    }

    function seed(address token, uint256 amount) external {
        MockToken(token).mint(address(this), amount);
    }

    function exactInputSingle(IUniswapV3SwapRouter.ExactInputSingleParams calldata p)
        external
        returns (uint256 amountOut)
    {
        uint256 amountIn = p.amountIn;
        address tokenIn = p.tokenIn;
        address tokenOut = p.tokenOut;
        uint24 fee = p.fee;
        address recipient = p.recipient;
        uint256 amountOutMinimum = p.amountOutMinimum;
        lastFee = fee;
        amountOut = amountIn * num / den;
        require(amountOut >= amountOutMinimum, "min");
        (bool ok,) = tokenIn.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", msg.sender, address(this), amountIn));
        require(ok, "pull");
        (bool ok2,) = tokenOut.call(abi.encodeWithSignature("transfer(address,uint256)", recipient, amountOut));
        require(ok2, "push");
    }
}

/// @notice A minimal Uniswap v4 PoolManager stand-in that implements the
///         unlock/callback/swap/sync/settle/take flash-accounting protocol.
///         Deltas: positive = the caller owes the pool; negative = the pool owes
///         the caller. `swap` returns ONE packed int256, upper 128 = amount0
///         (caller delta), lower 128 = amount1 (caller delta).
contract MockV4PoolManager {
    mapping(address => int256) public delta;
    address public syncedCurrency;
    uint256 public syncedReserves;
    bool public unlocked;
    address public currency0;
    address public currency1;

    uint256 public num = 5;
    uint256 public den = 1;

    function setPrice(uint256 n, uint256 d) external {
        num = n;
        den = d;
    }

    function setCurrencies(address c0, address c1) external {
        currency0 = c0;
        currency1 = c1;
    }

    function unlock(bytes calldata data) external returns (bytes memory) {
        require(!unlocked, "already unlocked");
        unlocked = true;
        bytes memory result = IUnlockCallbackLike(msg.sender).unlockCallback(data);
        require(delta[currency0] == 0 && delta[currency1] == 0, "unsettled");
        unlocked = false;
        return result;
    }

    function swap(PoolKey memory key, IPoolManagerLike.SwapParams memory params, bytes calldata)
        external
        returns (int256 balanceDelta)
    {
        require(unlocked, "locked");
        uint256 amountIn = uint256(-params.amountSpecified);
        uint256 amountOut = amountIn * num / den;
        int128 d0;
        int128 d1;
        // v4 sign convention: negative delta = the caller owes the pool.
        if (params.zeroForOne) {
            d0 = -int128(int256(amountIn));
            d1 = int128(int256(amountOut));
        } else {
            d1 = -int128(int256(amountIn));
            d0 = int128(int256(amountOut));
        }
        delta[key.currency0] += d0;
        delta[key.currency1] += d1;
        balanceDelta = (int256(d0) << 128) | int256(int128(d1) & int128((int256(1) << 128) - 1));
    }

    function sync(address currency) external {
        syncedCurrency = currency;
        syncedReserves = _bal(currency);
    }

    function settle() external payable returns (uint256 paid) {
        address c = syncedCurrency;
        if (c == address(0)) {
            paid = msg.value;
        } else {
            paid = _bal(c) - syncedReserves;
        }
        delta[c] += int256(paid); // the caller paid the pool: their negative delta moves toward zero
        syncedCurrency = address(0);
        syncedReserves = 0;
    }

    function take(address currency, address to, uint256 amount) external {
        delta[currency] -= int256(amount); // the pool paid the caller: their positive delta moves toward zero
        if (currency == address(0)) {
            (bool ok,) = to.call{value: amount}("");
            require(ok, "eth");
        } else {
            (bool ok,) = currency.call(abi.encodeWithSignature("transfer(address,uint256)", to, amount));
            require(ok, "push");
        }
    }

    function _bal(address c) internal view returns (uint256) {
        if (c == address(0)) return address(this).balance;
        (bool ok, bytes memory ret) = c.staticcall(abi.encodeWithSignature("balanceOf(address)", address(this)));
        if (!ok) return 0;
        return abi.decode(ret, (uint256));
    }

    function seed(address token, uint256 amount) external {
        MockToken(token).mint(address(this), amount);
    }

    receive() external payable {}
}

interface IUnlockCallbackLike {
    function unlockCallback(bytes calldata data) external returns (bytes memory);
}

interface IPoolManagerLike {
    struct SwapParams {
        bool zeroForOne;
        int256 amountSpecified;
        uint160 sqrtPriceLimitX96;
    }
}

/// @notice S-5: the three venue adapters through the router.
contract VenueTest is Test {
    SwapRouter router;
    MockToken a;
    MockToken b;
    MockWrapper wa;
    MockWrapper wb;
    Erc20WrapperAdapter generic;

    function setUp() public {
        router = new SwapRouter();
        generic = new Erc20WrapperAdapter(0);
        a = new MockToken("A", "A");
        b = new MockToken("B", "B");
        wa = new MockWrapper(address(a), "wa", "wa");
        wb = new MockWrapper(address(b), "wb", "wb");
    }

    receive() external payable {}

    function _wrappedIn(address wrapper, uint256 amount) internal {
        MockToken inner = MockToken(MockWrapper(wrapper).underlying());
        inner.mint(address(this), amount);
        inner.approve(wrapper, amount);
        MockWrapper(wrapper).wrap(amount);
        MockWrapper(wrapper).approve(address(router), amount);
    }

    function _unwrapStep(address wrapper) internal view returns (Step memory) {
        return Step({
            kind: StepKind.UNWRAP,
            target: address(generic),
            tokenIn: wrapper,
            tokenOut: MockWrapper(wrapper).underlying(),
            minOut: 0,
            data: ""
        });
    }

    function _wrapStep(address wrapper) internal view returns (Step memory) {
        return Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: MockWrapper(wrapper).underlying(),
            tokenOut: wrapper,
            minOut: 0,
            data: ""
        });
    }

    function testUniswapV2VenueQuoteAndSwap() public {
        MockV2Router v2 = new MockV2Router();
        v2.seed(address(b), 1_000_000 ether);
        UniswapV2Venue venue = new UniswapV2Venue(IUniswapV2Router(address(v2)));
        assertEq(venue.name(), "univ2");

        _wrappedIn(address(wa), 1 ether);
        Step[] memory steps = new Step[](3);
        steps[0] = _unwrapStep(address(wa));
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(a),
            tokenOut: address(b),
            minOut: 0,
            data: ""
        });
        steps[2] = _wrapStep(address(wb));

        uint256 quoted = router.quotePath(steps, 1 ether);
        uint256 out = router.swapPath(address(this), 1 ether, steps, 0, 0);
        assertEq(quoted, out);
        assertEq(out, 2 ether);
        assertEq(wb.balanceOf(address(this)), 2 ether);

        // multi-hop path in data
        address[] memory path = new address[](2);
        path[0] = address(a);
        path[1] = address(b);
        assertEq(venue.quote(address(a), address(b), 1 ether, abi.encode(path)), 2 ether);
    }

    function testUniswapV3VenueSwapNoQuote() public {
        MockV3Router v3 = new MockV3Router();
        v3.seed(address(b), 1_000_000 ether);
        UniswapV3Venue venue = new UniswapV3Venue(IUniswapV3SwapRouter(address(v3)));

        _wrappedIn(address(wa), 1 ether);
        Step[] memory steps = new Step[](3);
        steps[0] = _unwrapStep(address(wa));
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(a),
            tokenOut: address(b),
            minOut: 0,
            data: abi.encode(uint24(3000), new address[](0))
        });
        steps[2] = _wrapStep(address(wb));

        // v3 has no on-chain view quote: quotePath returns 0, execution still works
        assertEq(router.quotePath(steps, 1 ether), 0);
        uint256 out = router.swapPath(address(this), 1 ether, steps, 4 ether, 0);
        assertEq(out, 4 ether);
        assertEq(v3.lastFee(), 3000);
        assertEq(wb.balanceOf(address(this)), 4 ether);
    }

    function testUniswapV4VenueNativePool() public {
        MockV4PoolManager pm = new MockV4PoolManager();
        pm.setCurrencies(address(0), address(b)); // native pool: ETH (address(0)) as currency0
        pm.seed(address(b), 1_000_000 ether);
        vm.deal(address(pm), 100 ether);
        UniswapV4Venue venue = new UniswapV4Venue(IPoolManager(address(pm)));

        // v4 has no on-chain view quote
        assertEq(venue.quote(address(0), address(b), 1 ether, ""), 0);

        PoolKey memory key = PoolKey({
            currency0: address(0),
            currency1: address(b),
            fee: 3000,
            tickSpacing: 60,
            hooks: address(0)
        });
        bytes memory data = abi.encode(key, bytes(""), uint160(0));

        // path: native ETH -> (v4 pool) -> B -> wrap wb
        Step[] memory steps = new Step[](2);
        steps[0] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(0),
            tokenOut: address(b),
            minOut: 0,
            data: data
        });
        steps[1] = _wrapStep(address(wb));

        uint256 out = router.swapPath{value: 1 ether}(address(this), 1 ether, steps, 5 ether, 0);
        assertEq(out, 5 ether);
        assertEq(wb.balanceOf(address(this)), 5 ether);
    }

    function testUniswapV4VenueTokenToToken() public {
        MockV4PoolManager pm = new MockV4PoolManager();
        pm.setCurrencies(address(a), address(b));
        pm.seed(address(b), 1_000_000 ether);
        UniswapV4Venue venue = new UniswapV4Venue(IPoolManager(address(pm)));

        _wrappedIn(address(wa), 1 ether);
        PoolKey memory key = PoolKey({
            currency0: address(a),
            currency1: address(b),
            fee: 500,
            tickSpacing: 10,
            hooks: address(0)
        });
        Step[] memory steps = new Step[](3);
        steps[0] = _unwrapStep(address(wa));
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(a),
            tokenOut: address(b),
            minOut: 0,
            data: abi.encode(key, bytes(""), uint160(0))
        });
        steps[2] = _wrapStep(address(wb));

        uint256 out = router.swapPath(address(this), 1 ether, steps, 5 ether, 0);
        assertEq(out, 5 ether);
        assertEq(wb.balanceOf(address(this)), 5 ether);
    }

    function testUniswapV4VenueMinOutEnforced() public {
        MockV4PoolManager pm = new MockV4PoolManager();
        pm.setCurrencies(address(a), address(b));
        pm.seed(address(b), 1_000_000 ether);
        UniswapV4Venue venue = new UniswapV4Venue(IPoolManager(address(pm)));
        _wrappedIn(address(wa), 1 ether);
        PoolKey memory key = PoolKey({
            currency0: address(a),
            currency1: address(b),
            fee: 500,
            tickSpacing: 10,
            hooks: address(0)
        });
        Step[] memory steps = new Step[](3);
        steps[0] = _unwrapStep(address(wa));
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(a),
            tokenOut: address(b),
            minOut: 0,
            data: abi.encode(key, bytes(""), uint160(0))
        });
        steps[2] = _wrapStep(address(wb));
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, steps, 6 ether, 0);
    }

    function testUniswapV4VenueRejectsNonPoolManagerCallback() public {
        MockV4PoolManager pm = new MockV4PoolManager();
        UniswapV4Venue venue = new UniswapV4Venue(IPoolManager(address(pm)));
        vm.expectRevert();
        venue.unlockCallback(abi.encode(""));
    }
}
