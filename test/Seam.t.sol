// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {SwapRouter} from "../src/SwapRouter.sol";
import {Step, StepKind} from "../src/ISwapRouter.sol";
import {IWrapperAdapter} from "../src/IWrapperAdapter.sol";
import {ISwapVenue} from "../src/ISwapVenue.sol";
import {Erc20WrapperAdapter} from "../src/adapters/Erc20WrapperAdapter.sol";
import {Erc4626Adapter} from "../src/adapters/Erc4626Adapter.sol";
import {ShareWrapperAdapter} from "../src/adapters/ShareWrapperAdapter.sol";
import {WethAdapter} from "../src/adapters/WethAdapter.sol";
import {WrapperRegistry} from "../src/WrapperRegistry.sol";
import {
    MockToken, MockWrapper, MockOZWrapper, MockERC4626, MockShareToken, MockVenue
} from "./mocks/MockTokens.sol";

/// @notice A WETH stand-in: `deposit()` payable / `withdraw(uint)`.
contract MockWETH {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function deposit() public payable {
        balanceOf[msg.sender] += msg.value;
        totalSupply += msg.value;
    }

    function withdraw(uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "weth");
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        (bool ok,) = msg.sender.call{value: amount}("");
        require(ok, "eth");
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "weth");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "allow");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    receive() external payable {
        deposit();
    }
}

/// @notice The seam conformance: adapter claims/previews/moves + anchor walk +
///         registry is advisory. (S-1)
contract SeamTest is Test {
    SwapRouter router;
    MockToken inner;
    MockWrapper wrapper;
    Erc20WrapperAdapter adapter;

    function setUp() public {
        router = new SwapRouter();
        inner = new MockToken("DAI", "DAI");
        wrapper = new MockWrapper(address(inner), "wDAI", "wDAI");
        adapter = new Erc20WrapperAdapter(0);
    }

    function testGenericWrapperIsClaimedAndRoundTrips() public {
        assertTrue(adapter.claims(address(wrapper)));
        assertEq(adapter.innerOf(address(wrapper)), address(inner));
        // a plain ERC-20 (no underlying) is not claimed
        assertFalse(adapter.claims(address(inner)));
        // previews are 1:1
        assertEq(adapter.previewUnwrap(address(wrapper), 123), 123);
        assertEq(adapter.previewWrap(address(wrapper), 456), 456);

        inner.mint(address(this), 1000);
        inner.approve(address(adapter), 1000);
        uint256 out = adapter.wrap(address(wrapper), 1000, address(this));
        assertEq(out, 1000);
        assertEq(wrapper.balanceOf(address(this)), 1000);
        assertEq(inner.balanceOf(address(wrapper)), 1000);

        wrapper.approve(address(adapter), 1000);
        uint256 back = adapter.unwrap(address(wrapper), 1000, address(this));
        assertEq(back, 1000);
        assertEq(inner.balanceOf(address(this)), 1000);
        assertEq(wrapper.balanceOf(address(this)), 0);
    }

    function testUnknownTokenHasNoAdapter() public {
        assertFalse(adapter.claims(address(0xBEEF)));
        assertEq(adapter.claims(address(inner)), false);
    }

    function testAnchorWalkSameChain() public {
        IWrapperAdapter[] memory ads = new IWrapperAdapter[](1);
        ads[0] = adapter;
        address[] memory chain = router.anchorOf(address(wrapper), ads);
        assertEq(chain.length, 2);
        assertEq(chain[0], address(wrapper));
        assertEq(chain[1], address(inner));
    }

    function testAnchorWalkLongChainHasNoCap() public {
        // 6 nested wrappers: W6(W5(W4(W3(W2(W1(inner))))))
        MockToken base = new MockToken("B", "B");
        address cur = address(base);
        address[] memory ws = new address[](6);
        for (uint256 i = 0; i < 6; i++) {
            ws[i] = address(new MockWrapper(cur, "w", "w"));
            cur = ws[i];
        }
        IWrapperAdapter[] memory ads = new IWrapperAdapter[](1);
        ads[0] = adapter;
        address[] memory chain = router.anchorOf(cur, ads);
        assertEq(chain.length, 7);
        assertEq(chain[0], cur);
        assertEq(chain[6], address(base));
    }

    function testAnchorWalkCycleReverts() public {
        // a malicious adapter claiming a cycle a→b→a
        CycleAdapter cyc = new CycleAdapter();
        cyc.set(address(0xAAA), address(0xBBB));
        cyc.set(address(0xBBB), address(0xAAA));
        IWrapperAdapter[] memory ads = new IWrapperAdapter[](1);
        ads[0] = cyc;
        vm.expectRevert(abi.encodeWithSignature("WrapperCycle(address)", address(0xAAA)));
        router.anchorOf(address(0xAAA), ads);
    }

    function testRegistryIsDiscoveryOnly() public {
        WrapperRegistry reg = new WrapperRegistry();
        reg.setWrapperAdapter(address(wrapper), adapter);
        assertEq(reg.wrapperCount(), 1);
        assertEq(address(reg.wrapperAdapterOf(address(wrapper))), address(adapter));
        assertEq(reg.innerOf(address(wrapper)), address(inner));
        // a liar registered for a token that is not a wrapper of its adapter
        reg.setWrapperAdapter(address(inner), adapter);
        assertEq(reg.innerOf(address(inner)), address(0));
    }
}

/// @notice A cycle-producing adapter for the walk test.
contract CycleAdapter is IWrapperAdapter {
    mapping(address => address) public next;

    function set(address a, address b) external {
        next[a] = b;
    }

    function claims(address w) external view returns (bool) {
        return next[w] != address(0);
    }

    function innerOf(address w) external view returns (address) {
        return next[w];
    }

    function previewUnwrap(address, uint256 a) external pure returns (uint256) {
        return a;
    }

    function previewWrap(address, uint256 a) external pure returns (uint256) {
        return a;
    }

    function unwrap(address, uint256, address) external pure returns (uint256) {
        return 0;
    }

    function wrap(address, uint256, address) external payable returns (uint256) {
        return 0;
    }
}
