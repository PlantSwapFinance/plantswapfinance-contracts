// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract MockERC20 is ERC20 {
    uint8 private immutable _decimals;

    constructor(string memory name_, string memory symbol_, uint8 decimals_) ERC20(name_, symbol_) {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Burns 1% of every transfer.
contract FeeOnTransferERC20 is MockERC20 {
    constructor(uint8 decimals_) MockERC20("Fee", "FEE", decimals_) {}

    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) {
            uint256 fee = value / 100;
            super._update(from, address(0), fee);
            value -= fee;
        }
        super._update(from, to, value);
    }
}

interface IBuy {
    function buy(uint256 tokenAmount) external;
}

/// @dev Payment token that calls back into the sale during transferFrom.
contract ReentrantERC20 is MockERC20 {
    address public target;
    uint256 public reenterAmount;

    constructor() MockERC20("Reenter", "RE", 18) {}

    function arm(address target_, uint256 amount) external {
        target = target_;
        reenterAmount = amount;
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        if (target != address(0)) {
            address t = target;
            target = address(0);
            IBuy(t).buy(reenterAmount);
        }
        return super.transferFrom(from, to, value);
    }
}
