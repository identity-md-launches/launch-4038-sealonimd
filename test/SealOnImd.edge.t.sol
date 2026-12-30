// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SealOnImd} from "../src/SealOnImd.sol";
import {Launcher} from "./utils/Launcher.sol";
import {TestBase, Vm} from "./utils/TestBase.sol";

/// @dev Refuses every call and all ETH. A token that notified recipients could not pay it.
contract RefusesEverything {
    fallback() external payable {
        revert("refused");
    }
}

/// @notice Failure paths and boundary inputs that the token's own suite leaves open.
contract SealOnImdEdgeTest is TestBase {
    uint256 private constant SUPPLY = 1_000_000_000e18;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant SPENDER = address(0x5EED);

    SealOnImd private token;

    function setUp() public {
        token = new SealOnImd();
    }

    // ------------------------------------------------------------------ surface

    /// @dev Reads the selectors the runtime code dispatches on. Trying a list of names such as `mint`
    ///      or `pause` proves only that those names are absent; this proves there is nothing else.
    function test_RuntimeDispatchesOnlyTheNineERC20Functions() public view {
        bytes4[9] memory known = [
            token.name.selector,
            token.symbol.selector,
            token.decimals.selector,
            token.totalSupply.selector,
            token.balanceOf.selector,
            token.allowance.selector,
            token.transfer.selector,
            token.approve.selector,
            token.transferFrom.selector
        ];
        bytes memory code = address(token).code;
        uint256 found;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op < 0x60 || op > 0x7f) continue;
            uint256 size = op - 0x5f;
            // PUSHn selector, EQ. A selector with leading zero bytes is pushed in fewer than four.
            if (size <= 4 && i + size + 1 < code.length && code[i + size + 1] == 0x14) {
                uint32 selector;
                for (uint256 j = 1; j <= size; ++j) {
                    selector = (selector << 8) | uint8(code[i + j]);
                }
                bool expected;
                for (uint256 k; k < known.length; ++k) {
                    if (known[k] == bytes4(selector)) expected = true;
                }
                assertTrue(expected, "the token has a function outside ERC-20");
                ++found;
            }
            i += size;
        }
        assertEq(found, known.length, "the token lacks an ERC-20 function");
    }

    function test_UnknownAndTruncatedCallsRevert() public {
        bytes[5] memory calls = [
            bytes(""),
            hex"a9059c",
            abi.encodePacked(token.transfer.selector),
            abi.encodePacked(token.transfer.selector, abi.encode(ALICE)),
            abi.encodeWithSignature("burn(uint256)", 1)
        ];
        for (uint256 i; i < calls.length; ++i) {
            (bool ok,) = address(token).call(calls[i]);
            assertTrue(!ok, "a malformed call succeeded");
        }
        _assertUntouched();
    }

    /// @dev An address word with dirty upper bytes must not be truncated into a valid recipient.
    function testFuzz_DirtyAddressWordReverts(uint96 dirt) public {
        uint256 word = (bound(dirt, 1, type(uint96).max) << 160) | uint160(ALICE);
        (bool sent,) = address(token).call(abi.encodeWithSelector(token.transfer.selector, word, 1));
        (bool approved,) = address(token).call(abi.encodeWithSelector(token.approve.selector, word, 1));
        assertTrue(!sent && !approved, "a dirty address word was accepted");
        assertEq(token.balanceOf(ALICE), 0, "a dirty address word was truncated");
        _assertUntouched();
    }

    function test_EthIsRefusedOnEveryPathIn() public {
        vm.deal(address(this), 10 ether);
        (bool plain,) = address(token).call{value: 1}("");
        (bool withTransfer,) = address(token).call{value: 1}(abi.encodeCall(token.transfer, (ALICE, 1)));
        (bool withApprove,) = address(token).call{value: 1}(abi.encodeCall(token.approve, (ALICE, 1)));
        assertTrue(!plain && !withTransfer && !withApprove, "the token accepted ETH");
        assertEq(address(token).balance, 0, "the token holds ETH");
        assertEq(token.allowance(address(this), ALICE), 0, "a refused call set an allowance");
        _assertUntouched();

        bytes memory creation = type(SealOnImd).creationCode;
        address deployed;
        assembly ("memory-safe") {
            deployed := create(1, add(creation, 32), mload(creation))
        }
        assertEq(deployed, address(0), "the constructor accepted ETH");
    }

    // ------------------------------------------------------------------ issuance

    /// @dev The supply belongs to whoever deploys, not to the account that started the transaction.
    function test_LaunchInOneCallLeavesTheFactoryEmptyAndPowerless() public {
        Launcher launcher = new Launcher();
        vm.prank(ALICE);
        SealOnImd launched = launcher.launch(address(0xD157), address(0x9001), BOB);

        assertEq(launched.balanceOf(address(0xD157)), SUPPLY / 10, "swarm share");
        assertEq(launched.balanceOf(address(0x9001)), SUPPLY / 10 * 8, "pool share");
        assertEq(launched.balanceOf(BOB), SUPPLY / 10, "requester share");
        assertEq(launched.balanceOf(address(launcher)), 0, "the factory kept some");
        assertEq(launched.balanceOf(ALICE), 0, "the transaction sender received some");

        (bool ok, bytes memory out) =
            callAs(address(launcher), address(launched), abi.encodeCall(launched.transferFrom, (BOB, ALICE, 1)));
        _assertReverted(ok, out, _allowanceError(address(launcher), 0, 1));
        assertEq(launched.balanceOf(BOB), SUPPLY / 10, "the factory moved a holder's balance");
    }

    function test_DeploymentsShareNoState() public {
        vm.prank(ALICE);
        SealOnImd other = new SealOnImd();
        token.approve(SPENDER, 7);
        token.transfer(BOB, 5);
        assertEq(other.balanceOf(ALICE), SUPPLY, "the second deployer lacks its supply");
        assertEq(other.balanceOf(address(this)), 0, "the first deployer was credited twice");
        assertEq(other.balanceOf(BOB), 0, "a transfer leaked between deployments");
        assertEq(other.allowance(address(this), SPENDER), 0, "an allowance leaked between deployments");
    }

    // ------------------------------------------------------------------ transfers

    /// @dev Any recipient, including contracts, precompiles and the token, receives the exact amount.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_AnyRecipientIsCreditedInFull(address to, uint256 amount) public {
        if (to == address(0) || to == address(this)) to = BOB;
        amount = bound(amount, 0, SUPPLY);
        vm.recordLogs();
        assertTrue(token.transfer(to, amount), "transfer returned false");
        _assertOnlyLog(IERC20.Transfer.selector, address(this), to, amount);
        assertEq(token.balanceOf(to), amount, "the recipient was credited short");
        assertEq(token.balanceOf(address(this)), SUPPLY - amount, "the sender was charged wrongly");
        assertEq(token.totalSupply(), SUPPLY, "a transfer changed the supply");
    }

    function test_RecipientIsNeverCalled() public {
        address refuser = address(new RefusesEverything());
        assertTrue(token.transfer(refuser, 3), "transfer returned false");
        token.approve(address(this), 4);
        assertTrue(token.transferFrom(address(this), refuser, 4), "transferFrom returned false");
        assertEq(token.balanceOf(refuser), 7, "a refusing contract was not credited");
    }

    /// @dev One wei over is covered elsewhere; this covers the rest of the range up to the maximum,
    ///      where `balance + amount` would wrap.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_TransferOverBalanceReverts(uint256 balance, uint256 amount) public {
        balance = bound(balance, 0, SUPPLY);
        amount = bound(amount, balance + 1, type(uint256).max);
        token.transfer(ALICE, balance);
        (bool ok, bytes memory out) = callAs(ALICE, address(token), abi.encodeCall(token.transfer, (BOB, amount)));
        _assertReverted(ok, out, _balanceError(ALICE, balance, amount));
        // Paying oneself more than one holds must fail too, although no balance would change.
        (ok, out) = callAs(ALICE, address(token), abi.encodeCall(token.transfer, (ALICE, amount)));
        _assertReverted(ok, out, _balanceError(ALICE, balance, amount));
        assertEq(token.balanceOf(ALICE), balance, "a failed transfer charged the sender");
        assertEq(token.balanceOf(BOB), 0, "a failed transfer paid the recipient");
    }

    function test_MaximumTransferReverts() public {
        (bool ok, bytes memory out) = address(token).call(abi.encodeCall(token.transfer, (ALICE, type(uint256).max)));
        _assertReverted(ok, out, _balanceError(address(this), SUPPLY, type(uint256).max));
        _assertUntouched();
    }

    /// @dev Moving an amount in two parts and back again leaves everyone where they started.
    function testFuzz_SplitAndReturnLosesNothing(uint256 amount, uint256 part) public {
        amount = bound(amount, 0, SUPPLY);
        part = bound(part, 0, amount);
        token.transfer(ALICE, part);
        token.transfer(ALICE, amount - part);
        assertEq(token.balanceOf(ALICE), amount, "two parts differ from the whole");
        vm.prank(ALICE);
        token.transfer(address(this), amount);
        assertEq(token.balanceOf(ALICE), 0, "dust stayed behind");
        _assertUntouched();
    }

    // ------------------------------------------------------------------ zero address

    /// @dev Inside the token a transfer from zero is a mint and a transfer to zero is a burn. No
    ///      public call may reach either, whatever the amount and even if the sender were zero.
    function testFuzz_ZeroAddressCannotMintOrBurn(uint256 amount) public {
        bytes memory badSender = abi.encodeWithSelector(IERC20Errors.ERC20InvalidSender.selector, address(0));
        bytes memory badReceiver = abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0));
        bytes memory badApprover = abi.encodeWithSelector(IERC20Errors.ERC20InvalidApprover.selector, address(0));

        (bool ok, bytes memory out) =
            callAs(address(0), address(token), abi.encodeCall(token.transfer, (ALICE, amount)));
        _assertReverted(ok, out, badSender);
        (ok, out) = callAs(address(0), address(token), abi.encodeCall(token.approve, (ALICE, amount)));
        _assertReverted(ok, out, badApprover);
        (ok, out) = address(token).call(abi.encodeCall(token.transfer, (address(0), amount)));
        _assertReverted(ok, out, badReceiver);

        // From zero through an allowance: refused for want of one, and for zero wei as an approver.
        uint256 positive = bound(amount, 1, type(uint256).max);
        (ok, out) = callAs(ALICE, address(token), abi.encodeCall(token.transferFrom, (address(0), ALICE, positive)));
        _assertReverted(ok, out, _allowanceError(ALICE, 0, positive));
        (ok, out) = callAs(ALICE, address(token), abi.encodeCall(token.transferFrom, (address(0), ALICE, 0)));
        _assertReverted(ok, out, badApprover);

        // To zero through a sufficient allowance: refused, and the allowance is not consumed.
        token.approve(SPENDER, amount);
        (ok, out) =
            callAs(SPENDER, address(token), abi.encodeCall(token.transferFrom, (address(this), address(0), amount)));
        _assertReverted(ok, out, badReceiver);
        assertEq(token.allowance(address(this), SPENDER), amount, "a failed burn consumed the allowance");
        assertEq(token.balanceOf(ALICE), 0, "tokens came from the zero address");
        _assertUntouched();
    }

    // ------------------------------------------------------------------ allowances

    function test_AllowanceIsSpentOnceThenExhausted() public {
        token.approve(SPENDER, 10);
        bytes memory spend = abi.encodeCall(token.transferFrom, (address(this), BOB, 10));
        vm.recordLogs();
        (bool ok, bytes memory out) = callAs(SPENDER, address(token), spend);
        assertTrue(ok && abi.decode(out, (bool)), "the approved spend failed");
        _assertOnlyLog(IERC20.Transfer.selector, address(this), BOB, 10);
        (ok, out) = callAs(SPENDER, address(token), spend);
        _assertReverted(ok, out, _allowanceError(SPENDER, 0, 10));
        assertEq(token.balanceOf(BOB), 10, "the second spend paid out");
    }

    function test_ApprovalReplacesRatherThanAdds() public {
        token.approve(SPENDER, 10);
        token.approve(SPENDER, 10);
        assertEq(token.allowance(address(this), SPENDER), 10, "the same approval twice added up");
        vm.recordLogs();
        token.approve(SPENDER, 4);
        _assertOnlyLog(IERC20.Approval.selector, address(this), SPENDER, 4);
        (bool ok, bytes memory out) =
            callAs(SPENDER, address(token), abi.encodeCall(token.transferFrom, (address(this), BOB, 5)));
        _assertReverted(ok, out, _allowanceError(SPENDER, 4, 5));
    }

    /// @dev Only the maximum is unlimited. One less is an ordinary allowance and is consumed.
    function test_AllowanceOneBelowMaximumIsConsumed() public {
        token.approve(SPENDER, type(uint256).max - 1);
        vm.prank(SPENDER);
        token.transferFrom(address(this), BOB, 1);
        assertEq(token.allowance(address(this), SPENDER), type(uint256).max - 2, "the allowance was not consumed");
    }

    /// @dev An unlimited allowance lifts the allowance check only.
    function test_UnlimitedAllowanceCannotOverdraw() public {
        token.transfer(ALICE, 5);
        vm.prank(ALICE);
        token.approve(SPENDER, type(uint256).max);
        (bool ok, bytes memory out) =
            callAs(SPENDER, address(token), abi.encodeCall(token.transferFrom, (ALICE, BOB, 6)));
        _assertReverted(ok, out, _balanceError(ALICE, 5, 6));
        assertEq(token.balanceOf(ALICE), 5, "the holder was overdrawn");
    }

    /// @dev An allowance names one owner and one spender, in that order.
    function test_AllowanceBelongsToOneOwnerAndOneSpender() public {
        token.transfer(ALICE, 100);
        token.transfer(SPENDER, 100);
        vm.prank(ALICE);
        token.approve(SPENDER, 50);

        // A third party, the reverse direction, and another owner through the same spender.
        (bool ok, bytes memory out) = callAs(BOB, address(token), abi.encodeCall(token.transferFrom, (ALICE, BOB, 1)));
        _assertReverted(ok, out, _allowanceError(BOB, 0, 1));
        (ok, out) = callAs(ALICE, address(token), abi.encodeCall(token.transferFrom, (SPENDER, ALICE, 1)));
        _assertReverted(ok, out, _allowanceError(ALICE, 0, 1));
        (ok, out) = callAs(SPENDER, address(token), abi.encodeCall(token.transferFrom, (address(this), BOB, 1)));
        _assertReverted(ok, out, _allowanceError(SPENDER, 0, 1));
        assertEq(token.allowance(ALICE, SPENDER), 50, "a refused spend consumed the allowance");
    }

    /// @dev Owning the balance is not an allowance: `transferFrom` by the holder needs one too.
    function test_HolderNeedsAnAllowanceToUseTransferFrom() public {
        bytes memory spend = abi.encodeCall(token.transferFrom, (address(this), BOB, 1));
        (bool ok, bytes memory out) = address(token).call(spend);
        _assertReverted(ok, out, _allowanceError(address(this), 0, 1));
        token.approve(address(this), 1);
        (ok, out) = address(token).call(spend);
        assertTrue(ok && abi.decode(out, (bool)), "the holder's approved spend failed");
        assertEq(token.balanceOf(BOB), 1, "the recipient was not credited");
    }

    // ------------------------------------------------------------------ helpers

    function _assertUntouched() private view {
        assertEq(token.balanceOf(address(this)), SUPPLY, "the deployer's balance changed");
        assertEq(token.balanceOf(address(0)), 0, "the zero address holds tokens");
        assertEq(token.totalSupply(), SUPPLY, "the supply changed");
    }

    function _assertReverted(bool ok, bytes memory out, bytes memory expected) private pure {
        assertTrue(!ok, "the call succeeded");
        assertEq(out, expected, "the call reverted for another reason");
    }

    function _assertOnlyLog(bytes32 signature, address first, address second, uint256 value) private {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "expected exactly one event");
        assertEq(logs[0].emitter, address(token), "event emitter");
        assertEq(logs[0].topics.length, 3, "event topics");
        assertEq(logs[0].topics[0], signature, "event signature");
        assertEq(logs[0].topics[1], bytes32(uint256(uint160(first))), "first indexed address");
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(second))), "second indexed address");
        assertEq(logs[0].data, abi.encode(value), "event value");
    }

    function _balanceError(address from, uint256 balance, uint256 needed) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, balance, needed);
    }

    function _allowanceError(address spender, uint256 allowed, uint256 needed) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowed, needed);
    }
}
