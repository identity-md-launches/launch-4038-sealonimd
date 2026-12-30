// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SealOnImd} from "../src/SealOnImd.sol";
import {Launcher} from "./utils/Launcher.sol";
import {TestBase} from "./utils/TestBase.sol";

/// @notice Drives SEAL from the state a launch leaves, as seven accounts, with calls that must succeed
///         and calls that must fail. It keeps its own ledger of what each account should hold.
/// @dev The runner ignores a handler call that reverts, so a wrong outcome is written to `violation`
///      for an invariant to read instead of being asserted here.
contract SealHandler is TestBase {
    enum Action {
        Transfer,
        TransferAll,
        Approve,
        TransferFrom,
        TransferTooMuch,
        SpendTooMuch,
        OverdrawWithAllowance,
        ZeroAddress
    }

    SealOnImd public immutable token;
    address[] public actors;
    string public violation;

    mapping(address => uint256) public owed;
    mapping(address => mapping(address => uint256)) public allowed;
    mapping(Action => uint256) public done;

    constructor(SealOnImd token_, address[] memory actors_, uint256[] memory opening) {
        token = token_;
        actors = actors_;
        for (uint256 i; i < actors_.length; ++i) {
            owed[actors_[i]] = opening[i];
        }
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    // ------------------------------------------------------------------ calls that must succeed

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        _transfer(Action.Transfer, _funded(fromSeed), _actor(toSeed), amount);
    }

    function transferAll(uint256 fromSeed, uint256 toSeed) external {
        _transfer(Action.TransferAll, _funded(fromSeed), _actor(toSeed), type(uint256).max);
    }

    function approve(uint256 ownerSeed, uint256 spenderSeed, uint256 amount, uint256 kind) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        kind %= 4;
        if (kind == 0) amount = 0;
        else if (kind == 1) amount = type(uint256).max;
        else if (kind == 2) amount = bound(amount, 0, owed[owner]);
        _succeeds(owner, abi.encodeCall(token.approve, (spender, amount)), "approve failed");
        allowed[owner][spender] = amount;
        ++done[Action.Approve];
    }

    function transferFrom(uint256 ownerSeed, uint256 spenderSeed, uint256 toSeed, uint256 amount) external {
        address owner = _funded(ownerSeed);
        address spender = _actor(spenderSeed);
        address to = _actor(toSeed);
        // Of 49 pairs few have an allowance, so without this most spends would move nothing.
        if (allowed[owner][spender] == 0) {
            uint256 grant = bound(amount, 1, owed[owner]);
            _succeeds(owner, abi.encodeCall(token.approve, (spender, grant)), "approve failed");
            allowed[owner][spender] = grant;
        }
        uint256 allowance = allowed[owner][spender];
        amount = bound(amount, 0, allowance < owed[owner] ? allowance : owed[owner]);
        _succeeds(spender, abi.encodeCall(token.transferFrom, (owner, to, amount)), "an allowed spend failed");
        if (allowance != type(uint256).max) allowed[owner][spender] -= amount;
        owed[owner] -= amount;
        owed[to] += amount;
        if (amount != 0) ++done[Action.TransferFrom];
    }

    // ------------------------------------------------------------------ calls that must fail

    function transferTooMuch(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = _actor(fromSeed);
        amount = bound(amount, owed[from] + 1, type(uint256).max);
        _fails(
            from,
            abi.encodeCall(token.transfer, (_actor(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, owed[from], amount),
            "a transfer over the balance"
        );
        ++done[Action.TransferTooMuch];
    }

    function spendTooMuch(uint256 ownerSeed, uint256 spenderSeed, uint256 toSeed, uint256 amount) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        uint256 allowance = allowed[owner][spender];
        if (allowance == type(uint256).max) return;
        amount = bound(amount, allowance + 1, type(uint256).max);
        _fails(
            spender,
            abi.encodeCall(token.transferFrom, (owner, _actor(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowance, amount),
            "a spend over the allowance"
        );
        ++done[Action.SpendTooMuch];
    }

    function overdrawWithAllowance(uint256 ownerSeed, uint256 spenderSeed, uint256 toSeed, uint256 amount) external {
        address owner = _actor(ownerSeed);
        address spender = _actor(spenderSeed);
        amount = bound(amount, owed[owner] + 1, type(uint256).max);
        _succeeds(owner, abi.encodeCall(token.approve, (spender, amount)), "approve failed");
        allowed[owner][spender] = amount;
        _fails(
            spender,
            abi.encodeCall(token.transferFrom, (owner, _actor(toSeed), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, owner, owed[owner], amount),
            "an allowed spend over the balance"
        );
        ++done[Action.OverdrawWithAllowance];
    }

    function zeroAddress(uint256 callerSeed, uint256 amount) external {
        address caller = _actor(callerSeed);
        amount = bound(amount, 0, owed[caller]);
        _fails(
            caller,
            abi.encodeCall(token.transfer, (address(0), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)),
            "a transfer to zero"
        );
        _fails(
            caller,
            abi.encodeCall(token.approve, (address(0), amount)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0)),
            "an approval of zero"
        );
        _fails(
            caller,
            abi.encodeCall(token.transferFrom, (address(0), caller, amount + 1)),
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, caller, 0, amount + 1),
            "a spend from zero"
        );
        ++done[Action.ZeroAddress];
    }

    // ------------------------------------------------------------------ helpers

    function _transfer(Action action, address from, address to, uint256 amount) private {
        amount = bound(amount, 0, owed[from]);
        _succeeds(from, abi.encodeCall(token.transfer, (to, amount)), "a covered transfer failed");
        owed[from] -= amount;
        owed[to] += amount;
        if (amount != 0) ++done[action];
    }

    function _succeeds(address sender, bytes memory data, string memory what) private {
        (bool ok, bytes memory out) = callAs(sender, address(token), data);
        if (!ok || keccak256(out) != keccak256(abi.encode(true))) violation = what;
    }

    function _fails(address sender, bytes memory data, bytes memory expected, string memory what) private {
        (bool ok, bytes memory out) = callAs(sender, address(token), data);
        if (ok) violation = string.concat(what, " succeeded");
        else if (keccak256(out) != keccak256(expected)) violation = string.concat(what, " gave the wrong error");
    }

    function _actor(uint256 seed) private view returns (address) {
        return actors[seed % actors.length];
    }

    /// @dev The first account from `seed` on that holds something. One always does.
    function _funded(uint256 seed) private view returns (address) {
        for (uint256 i; i < actors.length; ++i) {
            address actor = actors[(seed % actors.length + i) % actors.length];
            if (owed[actor] != 0) return actor;
        }
        revert("nobody holds the supply");
    }
}

/// @notice What must hold after any sequence of calls, starting from a launched token.
contract SealOnImdInvariantTest is TestBase {
    uint256 private constant SUPPLY = 1_000_000_000e18;
    address private constant DISTRIBUTOR = address(0xD157);
    address private constant POOL_MANAGER = address(0x9001);
    address private constant REQUESTER = address(0x4E9);

    SealOnImd private token;
    SealHandler private handler;

    function setUp() public {
        Launcher launcher = new Launcher();
        token = launcher.launch(DISTRIBUTOR, POOL_MANAGER, REQUESTER);

        // The first three hold the supply. The factory and the token itself are the two addresses a
        // hidden privilege would favour; the last two are strangers.
        address[] memory actors = new address[](7);
        actors[0] = DISTRIBUTOR;
        actors[1] = POOL_MANAGER;
        actors[2] = REQUESTER;
        actors[3] = address(launcher);
        actors[4] = address(token);
        actors[5] = address(0xA11CE);
        actors[6] = address(0xB0B);
        uint256[] memory opening = new uint256[](7);
        opening[0] = launcher.SWARM();
        opening[1] = launcher.POOL();
        opening[2] = launcher.REQUESTER();
        handler = new SealHandler(token, actors, opening);
    }

    /// @dev Read by the runner: every call goes through the handler.
    function targetContracts() external view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    /// @dev Every kind of call does its work at least once here, so none of them is an empty step.
    function test_HandlerReachesEveryKindOfCall() public {
        handler.transfer(0, 5, 40);
        handler.transferAll(2, 6);
        handler.approve(5, 6, 30, 3);
        handler.transferFrom(5, 6, 3, 20);
        handler.transferTooMuch(5, 6, 0);
        handler.spendTooMuch(5, 6, 3, 0);
        handler.overdrawWithAllowance(5, 6, 3, 0);
        handler.zeroAddress(5, 1);
        for (uint256 i; i <= uint256(type(SealHandler.Action).max); ++i) {
            assertEq(handler.done(SealHandler.Action(i)), 1, "a kind of call did nothing");
        }
        assertEq(token.balanceOf(address(0xA11CE)), 20, "the holder's balance");
        invariant_SupplyAndLedgerHold();
        _assertAllowancesMatch();
    }

    /// @dev One function, so that each sequence is checked against all of these at once.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 128
    function invariant_SupplyAndLedgerHold() public view {
        assertEq(token.totalSupply(), SUPPLY, "the fixed supply changed");
        assertEq(token.balanceOf(address(0)), 0, "the zero address holds tokens");

        uint256 count = handler.actorCount();
        uint256 sum;
        for (uint256 i; i < count; ++i) {
            address holder = handler.actors(i);
            uint256 balance = token.balanceOf(holder);
            assertEq(balance, handler.owed(holder), "an account holds other than what it received less what it sent");
            sum += balance;
        }
        assertEq(sum, SUPPLY, "the balances do not add up to the supply");
        string memory violation = handler.violation();
        assertTrue(bytes(violation).length == 0, violation);
    }

    /// @dev After every sequence: allowances changed only as the calls said, and no holder is stuck.
    function afterInvariant() public {
        _assertAllowancesMatch();
        address last = address(0xE417);
        for (uint256 i; i < handler.actorCount(); ++i) {
            address holder = handler.actors(i);
            uint256 balance = token.balanceOf(holder);
            vm.prank(holder);
            assertTrue(token.transfer(last, balance), "a holder could not leave");
            assertEq(token.balanceOf(holder), 0, "a holder left dust behind");
        }
        assertEq(token.balanceOf(last), SUPPLY, "the exits do not add up to the supply");
    }

    function _assertAllowancesMatch() private view {
        uint256 count = handler.actorCount();
        for (uint256 i; i < count; ++i) {
            address holder = handler.actors(i);
            for (uint256 j; j < count; ++j) {
                address spender = handler.actors(j);
                assertEq(
                    token.allowance(holder, spender), handler.allowed(holder, spender), "an allowance moved on its own"
                );
            }
        }
    }
}
