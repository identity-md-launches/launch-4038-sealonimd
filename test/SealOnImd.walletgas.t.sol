// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {SealOnImd} from "../src/SealOnImd.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @notice SEAL never reads `gasleft()`, forwards gas or catches a failed call. These tests hold it to
///         that: each function a wallet sends does the same work at the estimated gas limit.
contract SealOnImdWalletGasTest is WalletGas {
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant SPENDER = address(0x5EED);

    SealOnImd private token;

    function setUp() public {
        token = new SealOnImd();
        token.transfer(ALICE, 100e18);
        vm.prank(ALICE);
        token.approve(SPENDER, 60e18);
    }

    function test_TransferAtWalletGas() public {
        assertSameAtWalletGas(ALICE, address(token), abi.encodeCall(token.transfer, (BOB, 1e18)));
        // Clearing the sender's balance earns a refund, so this needs more gas than it is charged.
        assertSameAtWalletGas(ALICE, address(token), abi.encodeCall(token.transfer, (BOB, 100e18)));
    }

    function test_ApproveAtWalletGas() public {
        assertSameAtWalletGas(ALICE, address(token), abi.encodeCall(token.approve, (BOB, 1e18)));
        assertSameAtWalletGas(ALICE, address(token), abi.encodeCall(token.approve, (SPENDER, 0)));
    }

    function test_TransferFromAtWalletGas() public {
        assertSameAtWalletGas(SPENDER, address(token), abi.encodeCall(token.transferFrom, (ALICE, BOB, 1e18)));
        assertSameAtWalletGas(SPENDER, address(token), abi.encodeCall(token.transferFrom, (ALICE, BOB, 60e18)));
    }
}
