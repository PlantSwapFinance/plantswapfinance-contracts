// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Testnet-only token anyone can mint (up to 10 000 whole tokens per call) to try the sale.
contract FaucetToken is ERC20 {
    uint8 private immutable _decimals;

    error FaucetLimit();

    constructor(string memory name_, string memory symbol_, uint8 decimals_) ERC20(name_, symbol_) {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }

    function mint(address to, uint256 amount) external {
        if (amount > 10_000 * 10 ** _decimals) revert FaucetLimit();
        _mint(to, amount);
    }

    /// @dev Lets the deployer seed the sale with more than the faucet limit.
    function mintOnce(address to, uint256 amount) external {
        if (seeded) revert FaucetLimit();
        seeded = true;
        _mint(to, amount);
    }

    bool public seeded;
}
