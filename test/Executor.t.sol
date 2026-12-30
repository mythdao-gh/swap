// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {SwapRouter} from "../src/SwapRouter.sol";
import {Step, StepKind} from "../src/ISwapRouter.sol";
import {IWrapperAdapter} from "../src/IWrapperAdapter.sol";
import {Erc20WrapperAdapter} from "../src/adapters/Erc20WrapperAdapter.sol";
import {WethAdapter} from "../src/adapters/WethAdapter.sol";
import {MockToken, MockWrapper, MockVenue, MockNoReturnToken} from "./mocks/MockTokens.sol";
import {MockWETH} from "./Seam.t.sol";

/// @notice The executor: explicit path, per-step balance delta, native ETH,
///         atomicity, fee-on-transfer, minOut, residue, non-standard ERC-20. (S-2)
contract ExecutorTest is Test {
    SwapRouter router;
    MockWETH weth;
    WethAdapter wethAdapter;
    MockToken dai;
    MockWrapper wethWrapped; // wrapper(WETH)
    MockWrapper daiWrapped; // wrapper(DAI)
    Erc20WrapperAdapter generic;
    MockVenue venue;

    address alice = address(0xA11CE);

    receive() external payable {}

    function setUp() public {
        router = new SwapRouter();
        weth = new MockWETH();
        wethAdapter = new WethAdapter(address(weth));
        dai = new MockToken("DAI", "DAI");
        wethWrapped = new MockWrapper(address(weth), "wWETH", "wWETH");
        daiWrapped = new MockWrapper(address(dai), "wDAI", "wDAI");
        generic = new Erc20WrapperAdapter(0);
        venue = new MockVenue();
        venue.setPrice(2, 1); // 1 WETH -> 2 DAI
        dai.mint(address(venue), 1_000_000 ether); // venue liquidity

        vm.deal(alice, 100 ether);
    }

    function _steps(address wrappedIn, address wrappedOut)
        internal
        view
        returns (Step[] memory steps)
    {
        steps = new Step[](3);
        steps[0] = Step({
            kind: StepKind.UNWRAP,
            target: address(generic),
            tokenIn: address(wrappedIn),
            tokenOut: address(weth),
            minOut: 0,
            data: ""
        });
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(weth),
            tokenOut: address(dai),
            minOut: 0,
            data: ""
        });
        steps[2] = Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(dai),
            tokenOut: address(wrappedOut),
            minOut: 0,
            data: ""
        });
    }

    function testWrapperToWrapperThroughVenue() public {
        // alice wraps 1 WETH into wWETH
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        assertEq(wethWrapped.balanceOf(address(this)), 1 ether);

        wethWrapped.approve(address(router), 1 ether);
        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        uint256 out = router.swapPath(address(this), 1 ether, steps, 2 ether, block.timestamp + 100);

        assertEq(out, 2 ether);
        assertEq(daiWrapped.balanceOf(address(this)), 2 ether);
        // no wrapper or inner left at the router
        assertEq(weth.balanceOf(address(router)), 0);
        assertEq(dai.balanceOf(address(router)), 0);
        assertEq(wethWrapped.balanceOf(address(router)), 0);
        assertEq(daiWrapped.balanceOf(address(router)), 0);
    }

    function testNativeInWrapStep() public {
        // alice sends native ETH: wrap to WETH, swap to DAI, wrap to wDAI
        Step[] memory steps = new Step[](3);
        steps[0] = Step({
            kind: StepKind.WRAP,
            target: address(wethAdapter),
            tokenIn: address(0),
            tokenOut: address(weth),
            minOut: 0,
            data: ""
        });
        steps[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(weth),
            tokenOut: address(dai),
            minOut: 0,
            data: ""
        });
        steps[2] = Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(dai),
            tokenOut: address(daiWrapped),
            minOut: 0,
            data: ""
        });
        uint256 out = router.swapPath{value: 1 ether}(address(this), 1 ether, steps, 2 ether, 0);
        assertEq(out, 2 ether);
        assertEq(daiWrapped.balanceOf(address(this)), 2 ether);
        assertEq(address(router).balance, 0);
    }

    function testNativeOut() public {
        // WETH -> native: unwrap step with WethAdapter, recipient gets ETH
        weth.deposit{value: 1 ether}();
        weth.approve(address(router), 1 ether);
        Step[] memory steps = new Step[](1);
        steps[0] = Step({
            kind: StepKind.UNWRAP,
            target: address(wethAdapter),
            tokenIn: address(weth),
            tokenOut: address(0),
            minOut: 0,
            data: ""
        });
        uint256 before_ = address(this).balance;
        uint256 out = router.swapPath(address(this), 1 ether, steps, 1 ether, 0);
        assertEq(out, 1 ether);
        assertEq(address(this).balance, before_ + 1 ether);
    }

    function testRevert_FailingLegRevertsWholeRoute() public {
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        wethWrapped.approve(address(router), 1 ether);

        venue.setBroken(true);
        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, steps, 0, 0);
        // the whole route reverted: alice still holds the wWETH
        assertEq(wethWrapped.balanceOf(address(this)), 1 ether);
    }

    function testFeeOnTransferInnerIsMeasuredNotTrusted() public {
        // DAI charges a 10% fee on transfer: the wrap step receives 10% less
        dai.setFeeBps(1000);
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        wethWrapped.approve(address(router), 1 ether);

        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        uint256 out = router.swapPath(address(this), 1 ether, steps, 0, 0);
        // venue pays 2 DAI; the transfer to the router delivers 1.8 (10% fee);
        // then the wrap step pulls 1.8 and only 1.62 arrives (the fee is charged
        // twice, once per transfer) — measured, not trusted
        assertEq(out, 1.62 ether);
        assertEq(daiWrapped.balanceOf(address(this)), 1.62 ether);
    }

    function testUnderMinOutRevertsAtLeg() public {
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        wethWrapped.approve(address(router), 1 ether);

        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        steps[1].minOut = 3 ether; // venue pays 2 DAI
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, steps, 0, 0);
    }

    function testRouteMinOutEnforced() public {
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        wethWrapped.approve(address(router), 1 ether);

        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, steps, 3 ether, 0);
    }

    function testDeadlineEnforced() public {
        weth.deposit{value: 1 ether}();
        weth.approve(address(wethWrapped), 1 ether);
        wethWrapped.wrap(1 ether);
        wethWrapped.approve(address(router), 1 ether);

        Step[] memory steps = _steps(address(wethWrapped), address(daiWrapped));
        vm.warp(1000);
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, steps, 0, 999);
    }

    function testNonStandardErc20Works() public {
        // a token whose transfer returns nothing, used as the inner of a wrapper
        MockNoReturnToken nrt = new MockNoReturnToken();
        nrt.mint(address(this), 100 ether);
        nrt.approve(address(router), 100 ether);

        MockVenue v2 = new MockVenue();
        v2.setPrice(1, 1);
        // venue must also handle a no-return token; reuse MockVenue via a small adapter
        NoReturnVenue nv = new NoReturnVenue(address(nrt), address(dai));
        dai.mint(address(nv), 100 ether);

        Step[] memory steps = new Step[](1);
        steps[0] = Step({
            kind: StepKind.VENUE,
            target: address(nv),
            tokenIn: address(nrt),
            tokenOut: address(dai),
            minOut: 0,
            data: ""
        });
        uint256 out = router.swapPath(address(this), 10 ether, steps, 10 ether, 0);
        assertEq(out, 10 ether);
        assertEq(dai.balanceOf(address(this)), 10 ether);
    }

    function testEmptyPathReverts() public {
        Step[] memory steps = new Step[](0);
        vm.expectRevert();
        router.swapPath(address(this), 1, steps, 0, 0);
    }

    function testNativeValueMismatchReverts() public {
        Step[] memory steps = new Step[](1);
        steps[0] = Step({
            kind: StepKind.WRAP,
            target: address(wethAdapter),
            tokenIn: address(0),
            tokenOut: address(weth),
            minOut: 0,
            data: ""
        });
        vm.expectRevert();
        router.swapPath{value: 1 ether}(address(this), 2 ether, steps, 0, 0);
    }
}

/// @notice A venue for a no-return ERC-20 input (pulls via a low-level call).
contract NoReturnVenue {
    address public tokenIn;
    address public tokenOut;

    constructor(address tokenIn_, address tokenOut_) {
        tokenIn = tokenIn_;
        tokenOut = tokenOut_;
    }

    function swap(address, address, uint256 amountIn, uint256 minOut, address to, bytes calldata)
        external
        returns (uint256 amountOut)
    {
        (bool ok,) = tokenIn.call(abi.encodeWithSignature("transferFrom(address,address,uint256)", msg.sender, address(this), amountIn));
        require(ok, "pull");
        amountOut = amountIn;
        require(amountOut >= minOut, "min");
        (bool sent,) = tokenOut.call(abi.encodeWithSignature("transfer(address,uint256)", to, amountOut));
        require(sent, "push");
    }
}
