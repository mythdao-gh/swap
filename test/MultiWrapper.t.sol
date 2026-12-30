// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {SwapRouter} from "../src/SwapRouter.sol";
import {Step, StepKind} from "../src/ISwapRouter.sol";
import {IWrapperAdapter} from "../src/IWrapperAdapter.sol";
import {Erc20WrapperAdapter} from "../src/adapters/Erc20WrapperAdapter.sol";
import {Erc4626Adapter} from "../src/adapters/Erc4626Adapter.sol";
import {ShareWrapperAdapter} from "../src/adapters/ShareWrapperAdapter.sol";
import {Erc4626Adapter as VaultAdapter} from "../src/adapters/Erc4626Adapter.sol";
import {MockToken, MockWrapper, MockERC4626, MockShareToken, MockVenue, MockOZWrapper} from "./mocks/MockTokens.sol";
import {MockWETH} from "./Seam.t.sol";

/// @notice S-3: multi-wrapper chains (one step per layer), same-anchor no-venue,
///         multi-hop venues, nested INNER_SWAP, quotePath rounding.
///         S-4: ERC-4626 vault shares, sc-style basket shares (named inner),
///         OutcomeToken-shaped wrapper excluded.
contract MultiWrapperTest is Test {
    SwapRouter router;
    Erc20WrapperAdapter generic;
    MockToken base;
    MockWrapper w1;
    MockWrapper w2;
    MockWrapper w3;
    MockToken other;
    MockVenue venue;

    function setUp() public {
        router = new SwapRouter();
        generic = new Erc20WrapperAdapter(0);
        base = new MockToken("BASE", "BASE");
        w1 = new MockWrapper(address(base), "w1", "w1");
        w2 = new MockWrapper(address(w1), "w2", "w2");
        w3 = new MockWrapper(address(w2), "w3", "w3");
        other = new MockToken("OTHER", "OTHER");
        venue = new MockVenue();
        venue.setPrice(3, 1);
        other.mint(address(venue), 1_000_000 ether);
    }

    receive() external payable {}

    /// @dev Build a chain of UNWRAP steps from `w` down to `base` (one per layer),
    ///      then (optionally) a VENUE hop, then a chain of WRAP steps up to `out`.
    function _unwrapChain(address from, uint256 layers) internal view returns (Step[] memory steps) {
        steps = new Step[](layers);
        address cur = from;
        for (uint256 i = 0; i < layers; i++) {
            (bool ok, bytes memory ret) = cur.staticcall(abi.encodeWithSignature("underlying()"));
            require(ok, "no underlying");
            address inner = abi.decode(ret, (address));
            steps[i] = Step({
                kind: StepKind.UNWRAP,
                target: address(generic),
                tokenIn: cur,
                tokenOut: inner,
                minOut: 0,
                data: ""
            });
            cur = inner;
        }
    }

    function _wrapChain(address from, address to, uint256 layers) internal view returns (Step[] memory steps) {
        steps = new Step[](layers);
        address cur = from;
        for (uint256 i = 0; i < layers; i++) {
            (bool ok, bytes memory ret) = to.staticcall(abi.encodeWithSignature("underlying()"));
            require(ok, "no underlying");
            address inner = abi.decode(ret, (address));
            steps[i] = Step({
                kind: StepKind.WRAP,
                target: address(generic),
                tokenIn: cur,
                tokenOut: to,
                minOut: 0,
                data: ""
            });
            cur = to;
            to = inner;
        }
    }

    function _concat(Step[] memory a, Step[] memory b) internal pure returns (Step[] memory out) {
        out = new Step[](a.length + b.length);
        for (uint256 i = 0; i < a.length; i++) out[i] = a[i];
        for (uint256 i = 0; i < b.length; i++) out[a.length + i] = b[i];
    }

    function testThreeLayerChainOneStepPerLayer() public {
        // fund alice with w3: base -> w1 -> w2 -> w3 (1 base each)
        base.mint(address(this), 1 ether);
        base.approve(address(w1), 1 ether);
        w1.wrap(1 ether);
        w1.approve(address(w2), 1 ether);
        w2.wrap(1 ether);
        w2.approve(address(w3), 1 ether);
        w3.wrap(1 ether);
        assertEq(w3.balanceOf(address(this)), 1 ether);

        // path: w3 -> w2 -> w1 -> base (3 UNWRAP steps), VENUE base->other, no wrap
        Step[] memory down = _unwrapChain(address(w3), 3);
        assertEq(down.length, 3);
        assertEq(down[0].tokenOut, address(w2));
        assertEq(down[1].tokenOut, address(w1));
        assertEq(down[2].tokenOut, address(base));

        Step[] memory hop = new Step[](1);
        hop[0] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(base),
            tokenOut: address(other),
            minOut: 0,
            data: ""
        });
        Step[] memory path = _concat(down, hop);

        w3.approve(address(router), 1 ether);
        uint256 out = router.swapPath(address(this), 1 ether, path, 3 ether, 0);
        assertEq(out, 3 ether);
        assertEq(other.balanceOf(address(this)), 3 ether);
        assertEq(w3.balanceOf(address(router)), 0);
    }

    function testSameAnchorNeedsNoVenue() public {
        // wrapper(DAI) -> wrapper(other) with both over the SAME base: no venue needed
        MockWrapper a = new MockWrapper(address(base), "a", "a");
        MockToken dai = new MockToken("DAI2", "DAI2");
        // same anchor = base: use a wrapper over base and a wrapper over the same base
        MockWrapper b = new MockWrapper(address(base), "b", "b");
        base.mint(address(this), 10 ether);
        base.approve(address(a), 10 ether);
        a.wrap(10 ether);

        a.approve(address(router), 10 ether);
        Step[] memory path = new Step[](2);
        path[0] = Step({
            kind: StepKind.UNWRAP,
            target: address(generic),
            tokenIn: address(a),
            tokenOut: address(base),
            minOut: 0,
            data: ""
        });
        path[1] = Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(base),
            tokenOut: address(b),
            minOut: 0,
            data: ""
        });
        uint256 out = router.swapPath(address(this), 10 ether, path, 10 ether, 0);
        assertEq(out, 10 ether);
        assertEq(b.balanceOf(address(this)), 10 ether);
        // reference the unused token so the test reads honestly
        assertEq(dai.balanceOf(address(this)), 0);
    }

    function testNestedInnerSwap() public {
        // nested path: UNWRAP w2 -> base, then INNER_SWAP of [VENUE base->other] + [WRAP other->a]
        MockWrapper a = new MockWrapper(address(other), "a", "a");
        base.mint(address(this), 1 ether);
        base.approve(address(w1), 1 ether);
        w1.wrap(1 ether);

        Step[] memory inner = new Step[](2);
        inner[0] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(base),
            tokenOut: address(other),
            minOut: 0,
            data: ""
        });
        inner[1] = Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(other),
            tokenOut: address(a),
            minOut: 0,
            data: ""
        });

        Step[] memory path = new Step[](2);
        path[0] = Step({
            kind: StepKind.UNWRAP,
            target: address(generic),
            tokenIn: address(w1),
            tokenOut: address(base),
            minOut: 0,
            data: ""
        });
        path[1] = Step({
            kind: StepKind.INNER_SWAP,
            target: address(0),
            tokenIn: address(base),
            tokenOut: address(a),
            minOut: 0,
            data: abi.encode(inner)
        });

        w1.approve(address(router), 1 ether);
        uint256 out = router.swapPath(address(this), 1 ether, path, 3 ether, 0);
        assertEq(out, 3 ether);
        assertEq(a.balanceOf(address(this)), 3 ether);
    }

    function testNestedShapeMismatchReverts() public {
        Step[] memory inner = new Step[](1);
        inner[0] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(base),
            tokenOut: address(other),
            minOut: 0,
            data: ""
        });
        Step[] memory path = new Step[](1);
        path[0] = Step({
            kind: StepKind.INNER_SWAP,
            target: address(0),
            tokenIn: address(base),
            tokenOut: address(base), // mismatch: inner ends at `other`
            minOut: 0,
            data: abi.encode(inner)
        });
        base.mint(address(this), 1 ether);
        base.approve(address(router), 1 ether);
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, path, 0, 0);
    }

    function testQuoteMatchesExecutedAmount() public {
        base.mint(address(this), 1 ether);
        base.approve(address(w1), 1 ether);
        w1.wrap(1 ether);
        w1.approve(address(router), 1 ether);

        Step[] memory path = new Step[](3);
        path[0] = Step({
            kind: StepKind.UNWRAP,
            target: address(generic),
            tokenIn: address(w1),
            tokenOut: address(base),
            minOut: 0,
            data: ""
        });
        path[1] = Step({
            kind: StepKind.VENUE,
            target: address(venue),
            tokenIn: address(base),
            tokenOut: address(other),
            minOut: 0,
            data: ""
        });
        path[2] = Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(other),
            tokenOut: address(w3), // any wrapper with underlying other? no: w3 wraps w2
            minOut: 0,
            data: ""
        });
        // only the first two steps are valid; quote path of the valid prefix
        Step[] memory valid = new Step[](2);
        valid[0] = path[0];
        valid[1] = path[1];
        uint256 quoted = router.quotePath(valid, 1 ether);
        uint256 out = router.swapPath(address(this), 1 ether, valid, 0, 0);
        assertEq(quoted, out);
        assertEq(quoted, 3 ether);
    }

    // ---------------------------------------------------------------- S-4

    function testErc4626SharesSwapToBase() public {
        MockERC4626 vault = new MockERC4626(address(base), "vBASE", "vBASE");
        vault.setRate(2e18); // 1 share = 2 base
        base.mint(address(this), 100 ether);
        base.approve(address(vault), 100 ether);
        uint256 shares = vault.deposit(100 ether, address(this)); // 50 shares
        assertEq(shares, 50 ether);

        Erc4626Adapter vaultAdapter = new Erc4626Adapter();
        assertTrue(vaultAdapter.claims(address(vault)));
        assertEq(vaultAdapter.innerOf(address(vault)), address(base));
        assertEq(vaultAdapter.previewUnwrap(address(vault), 50 ether), 100 ether);
        assertEq(vaultAdapter.previewWrap(address(vault), 100 ether), 50 ether);

        vault.approve(address(router), 50 ether);
        uint256 quoted = router.quotePath(
            _one(Step({
                kind: StepKind.UNWRAP,
                target: address(vaultAdapter),
                tokenIn: address(vault),
                tokenOut: address(base),
                minOut: 0,
                data: ""
            })),
            50 ether
        );
        uint256 out = router.swapPath(
            address(this),
            50 ether,
            _one(Step({
                kind: StepKind.UNWRAP,
                target: address(vaultAdapter),
                tokenIn: address(vault),
                tokenOut: address(base),
                minOut: 0,
                data: ""
            })),
            0,
            0
        );
        assertEq(out, 100 ether);
        assertEq(quoted, out); // quote rounding == executed amount
        assertEq(base.balanceOf(address(this)), 100 ether);
    }

    function testScShareNamedInner() public {
        MockShareToken share = new MockShareToken("SHARE", "SHARE");
        base.mint(address(this), 100 ether);
        base.approve(address(share), 100 ether);
        // deposit 100 base → 100 shares (first depositor), no fee
        share.deposit(address(base), 100 ether, address(this), address(this));
        assertEq(share.balanceOf(address(this)), 100 ether);

        ShareWrapperAdapter adapter = new ShareWrapperAdapter(address(share), address(base), 0);
        assertTrue(adapter.claims(address(share)));
        assertEq(adapter.innerOf(address(share)), address(base));
        assertEq(adapter.previewUnwrap(address(share), 10 ether), 10 ether);

        share.approve(address(router), 100 ether);
        uint256 out = router.swapPath(
            address(this),
            100 ether,
            _one(Step({
                kind: StepKind.UNWRAP,
                target: address(adapter),
                tokenIn: address(share),
                tokenOut: address(base),
                minOut: 0,
                data: ""
            })),
            100 ether,
            0
        );
        assertEq(out, 100 ether);
        assertEq(base.balanceOf(address(this)), 100 ether);
    }

    function testScShareNamedInnerIsNotClaimedByAnotherAdapter() public {
        MockShareToken s1 = new MockShareToken("S1", "S1");
        MockShareToken s2 = new MockShareToken("S2", "S2");
        ShareWrapperAdapter a1 = new ShareWrapperAdapter(address(s1), address(base), 0);
        assertTrue(a1.claims(address(s1)));
        assertFalse(a1.claims(address(s2))); // never auto-claims another basket
        // the generic adapter must not claim a basket either (no underlying())
        assertFalse(generic.claims(address(s1)));
    }

    function testScShareDepositFeeInQuote() public {
        MockShareToken share = new MockShareToken("SHARE", "SHARE");
        share.setMargin(address(base), 3); // fee = gross >> 3 = 12.5%
        base.mint(address(this), 100 ether);
        base.approve(address(share), 100 ether);
        share.deposit(address(base), 100 ether, address(this), address(this));
        ShareWrapperAdapter adapter = new ShareWrapperAdapter(address(share), address(base), 0);
        // 100 base => gross 100 shares, fee 12.5 => 87.5 shares
        assertEq(adapter.previewWrap(address(share), 100 ether), 87.5 ether);
        assertEq(adapter.previewUnwrap(address(share), 100 ether), 100 ether);
    }

    function testOutcomeTokenStyleWrapperFailsClosed() public {
        // an outcome token: underlying() exists and wrap/unwrap selectors exist,
        // but they revert ("use Event.deposit"). The bytecode probe cannot tell a
        // reverting stub from a real wrapper, so `claims` may report true — the
        // guarantee is fail-closed: using it as a wrapper reverts the whole route.
        RevertingWrapper outcome = new RevertingWrapper(address(base));
        base.mint(address(this), 1 ether);
        base.approve(address(outcome), 1 ether);
        // build a wrap path through the generic adapter: wrap reverts -> route reverts
        Step[] memory path = _one(Step({
            kind: StepKind.WRAP,
            target: address(generic),
            tokenIn: address(base),
            tokenOut: address(outcome),
            minOut: 0,
            data: ""
        }));
        base.approve(address(router), 1 ether);
        vm.expectRevert();
        router.swapPath(address(this), 1 ether, path, 0, 0);
        // and nothing moved
        assertEq(base.balanceOf(address(this)), 1 ether);
    }

    function _one(Step memory s) internal pure returns (Step[] memory steps) {
        steps = new Step[](1);
        steps[0] = s;
    }

    /// @dev A helper contract used only to assert the wrapper was probed at all.
    function CodeScanHasUnderlying(address target) internal view returns (bool) {
        (bool ok,) = target.staticcall(abi.encodeWithSignature("underlying()"));
        return ok;
    }
}

/// @notice An OutcomeToken-shaped wrapper: `underlying()` exists, `wrap`/`unwrap`
///         exist as selectors but revert ("use Event.deposit").
contract RevertingWrapper {
    address public underlying;
    address public asset;

    constructor(address underlying_) {
        underlying = underlying_;
    }

    function wrap(uint256) external pure {
        revert("use Event.deposit");
    }

    function unwrap(uint256) external pure {
        revert("use Event.redeem");
    }
}
