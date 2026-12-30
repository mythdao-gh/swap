// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IWrapperAdapter} from "../../src/IWrapperAdapter.sol";
import {ISwapVenue} from "../../src/ISwapVenue.sol";

/// @notice A minimal ERC-20 with mint/approve/transferFrom, plus an optional
///         fee-on-transfer mode so the executor's balance-delta accounting is
///         exercised against a short delivery.
contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;
    uint256 public feeBps; // 0 = no fee; else deducted from the received amount
    string public name;
    string public symbol;
    uint8 public decimals = 18;

    constructor(string memory name_, string memory symbol_) {
        name = name_;
        symbol = symbol_;
    }

    function setFeeBps(uint256 fee) external {
        feeBps = fee;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "allowance");
        allowance[from][msg.sender] -= amount;
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal virtual {
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        uint256 fee = amount * feeBps / 10_000;
        balanceOf[to] += amount - fee;
        if (fee > 0) {
            balanceOf[address(0xdead)] += fee;
            totalSupply -= fee;
        }
    }
}

/// @notice A 1:1 `FakeableERC20`-shaped wrapper: `underlying()`, `wrap(uint)`,
///         `unwrap(uint)`, and a `fake` leg that `unwrap` must NOT pay.
contract MockWrapper is MockToken {
    address public underlying;
    mapping(address => uint256) public fake;
    mapping(address => uint256) public real;

    /// @dev Proportional real move on every transfer (mirrors FakeableERC20).
    function _move(address from, address to, uint256 amount) internal override {
        uint256 s = balanceOf[from];
        require(s >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        if (s == 0) return;
        uint256 rMoved = (amount * real[from]) / s;
        real[from] -= rMoved;
        real[to] += rMoved;
    }

    constructor(address underlying_, string memory name_, string memory symbol_) MockToken(name_, symbol_) {
        underlying = underlying_;
    }

    function wrap(uint256 amount) external {
        require(MockToken(underlying).transferFrom(msg.sender, address(this), amount), "xfer");
        real[msg.sender] += amount;
        balanceOf[msg.sender] += amount;
        totalSupply += amount;
    }

    function unwrap(uint256 amount) external {
        require(real[msg.sender] >= amount, "real");
        real[msg.sender] -= amount;
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        require(MockToken(underlying).transfer(msg.sender, amount), "xfer");
    }

    /// @notice Helper used only by the tests: pre-fund the wrapper vault.
    function mintBacking(address to, uint256 amount) external {
        require(MockToken(underlying).transferFrom(msg.sender, address(this), amount), "xfer");
        balanceOf[to] += amount;
        real[to] += amount;
        totalSupply += amount;
    }

    /// @notice Simulate the fake leg: adds balance without backing.
    function mintFake(address to, uint256 amount) external {
        fake[to] += amount;
        balanceOf[to] += amount;
        totalSupply += amount;
    }
}

/// @notice An OZ `ERC20Wrapper`-shaped wrapper (`depositFor`/`withdrawTo`).
contract MockOZWrapper is MockToken {
    address public underlying;

    constructor(address underlying_, string memory name_, string memory symbol_) MockToken(name_, symbol_) {
        underlying = underlying_;
    }

    function depositFor(address account, uint256 amount) external returns (bool) {
        require(MockToken(underlying).transferFrom(msg.sender, address(this), amount), "xfer");
        balanceOf[account] += amount;
        totalSupply += amount;
        return true;
    }

    function withdrawTo(address account, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        require(MockToken(underlying).transfer(account, amount), "xfer");
        return true;
    }
}

/// @notice An ERC-4626-shaped vault: shares ↔ `asset()` at a settable rate.
contract MockERC4626 is MockToken {
    address public asset;
    uint256 public rate = 1e18; // assets per 1e18 shares

    constructor(address asset_, string memory name_, string memory symbol_) MockToken(name_, symbol_) {
        asset = asset_;
    }

    function setRate(uint256 r) external {
        rate = r;
    }

    function previewRedeem(uint256 shares) public view returns (uint256) {
        return shares * rate / 1e18;
    }

    function previewDeposit(uint256 assets) public view returns (uint256) {
        return assets * 1e18 / rate;
    }

    function convertToAssets(uint256 shares) external view returns (uint256) {
        return previewRedeem(shares);
    }

    function convertToShares(uint256 assets) external view returns (uint256) {
        return previewDeposit(assets);
    }

    function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
        require(MockToken(asset).transferFrom(msg.sender, address(this), assets), "xfer");
        shares = previewDeposit(assets);
        balanceOf[receiver] += shares;
        totalSupply += shares;
    }

    function redeem(uint256 shares, address receiver, address owner) external returns (uint256 assets) {
        if (owner != msg.sender) require(allowance[owner][msg.sender] >= shares, "allowance");
        require(balanceOf[owner] >= shares, "balance");
        balanceOf[owner] -= shares;
        if (owner != msg.sender) allowance[owner][msg.sender] -= shares;
        totalSupply -= shares;
        assets = previewRedeem(shares);
        require(MockToken(asset).transfer(receiver, assets), "xfer");
    }
}

/// @notice A basket share wrapper shaped like `sc.Token`:
///         `deposit(asset, amount, target, src)` / `widthdraw(asset, shares, to)`
///         with the share ratio and a deposit fee in bits (`margin`).
contract MockShareToken is MockToken {

    mapping(address => uint256) public margin; // fee bits: fee = gross >> margin[asset]

    constructor(string memory name_, string memory symbol_) MockToken(name_, symbol_) {}

    function setMargin(address asset, uint256 bits) external {
        margin[asset] = bits;
    }

    function deposit(address asset, uint256 amount, address target, address src) external returns (uint256 r) {
        uint256 backing = MockToken(asset).balanceOf(address(this));
        uint256 supply = totalSupply;
        r = supply == 0 ? amount : (amount * supply) / backing;
        require(MockToken(asset).transferFrom(src, address(this), amount), "xfer");
        uint256 feeBits = margin[asset];
        if (feeBits != 0) {
            uint256 fee = r >> feeBits;
            r -= fee;
            balanceOf[address(this)] += fee;
            totalSupply += fee;
        }
        balanceOf[target] += r;
        totalSupply += r;
    }

    function widthdraw(address asset, uint256 amount, address target) external returns (uint256 result) {
        uint256 backing = MockToken(asset).balanceOf(address(this));
        result = (amount * backing) / totalSupply;
        require(balanceOf[msg.sender] >= amount, "shares");
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        require(MockToken(asset).transfer(target, result), "xfer");
    }
}

/// @notice A mock swap venue: a constant price (out = in * num / den), exact
///         balance accounting, optional fee-on-transfer.
contract MockVenue is ISwapVenue {
    uint256 public num = 1;
    uint256 public den = 1;
    bool public broken;
    uint256 public reverts;

    error Broke();

    function name() external pure returns (string memory) {
        return "mock";
    }

    function setPrice(uint256 n, uint256 d) external {
        num = n;
        den = d;
    }

    function setBroken(bool b) external {
        broken = b;
    }

    function quote(address, address, uint256 amountIn, bytes calldata) external view returns (uint256) {
        if (broken) return 0;
        return amountIn * num / den;
    }

    function swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address to, bytes calldata)
        external
        payable
        returns (uint256 amountOut)
    {
        if (broken) revert Broke();
        uint256 inBefore = tokenIn == address(0) ? address(this).balance - msg.value : MockToken(tokenIn).balanceOf(address(this));
        if (tokenIn != address(0)) {
            require(MockToken(tokenIn).transferFrom(msg.sender, address(this), amountIn), "xfer");
        }
        inBefore;
        amountOut = amountIn * num / den;
        require(amountOut >= minOut, "minOut");
        if (tokenOut == address(0)) {
            (bool ok,) = to.call{value: amountOut}("");
            require(ok, "eth");
        } else {
            require(MockToken(tokenOut).transfer(to, amountOut), "xfer");
        }
    }

    receive() external payable {}
}

/// @notice A USDT-style token: transfer/transferFrom return NOTHING (no bool).
contract MockNoReturnToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address to, uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        require(allowance[from][msg.sender] >= amount, "allowance");
        allowance[from][msg.sender] -= amount;
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}
