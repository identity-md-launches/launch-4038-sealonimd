// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Fixed supply of one billion SEAL with 18 decimals.
contract SealOnImd is ERC20 {
    uint256 private constant FIXED_SUPPLY = 1_000_000_000e18;

    /// @dev The launch factory is the immediate deployer and handles all distribution.
    constructor() ERC20("SealOnImd", "SEAL") {
        _mint(msg.sender, FIXED_SUPPLY);
    }
}
