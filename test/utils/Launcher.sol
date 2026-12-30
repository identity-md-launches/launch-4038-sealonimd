// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SealOnImd} from "../../src/SealOnImd.sol";

/// @notice Stands in for the launch factory: CREATE2 and all three allocations in one call, as they
///         happen in one transaction on chain.
contract Launcher {
    uint256 public constant SWARM = 100_000_000e18;
    uint256 public constant POOL = 800_000_000e18;
    uint256 public constant REQUESTER = 100_000_000e18;

    function launch(address distributor, address poolManager, address requester) external returns (SealOnImd token) {
        token = new SealOnImd{salt: bytes32(uint256(1))}();
        require(token.transfer(distributor, SWARM), "swarm share");
        require(token.transfer(poolManager, POOL), "pool share");
        require(token.transfer(requester, REQUESTER), "requester share");
    }
}
