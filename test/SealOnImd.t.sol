// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SealOnImd} from "../src/SealOnImd.sol";

interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    function expectEmit(address emitter) external;
    function expectRevert(bytes calldata reason) external;
    function prank(address sender) external;
}

contract SealOnImdTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SUPPLY = 10 ** 27;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant SPENDER = address(0x5EED);

    SealOnImd private token;

    function setUp() public {
        token = new SealOnImd();
    }

    function test_MetadataAndInitialBalances() public view {
        assert(keccak256(bytes(token.name())) == keccak256("SealOnImd"));
        assert(keccak256(bytes(token.symbol())) == keccak256("SEAL"));
        assert(token.decimals() == 18);
        assert(token.totalSupply() == SUPPLY);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(address(token)) == 0);
    }

    function test_Create2FactoryReceivesOneMint() public {
        vm.recordLogs();
        SealOnImd launched = new SealOnImd{salt: keccak256("SEAL")}();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assert(logs.length == 1);
        assert(logs[0].emitter == address(launched));
        assert(logs[0].topics.length == 3);
        assert(logs[0].topics[0] == IERC20.Transfer.selector);
        assert(logs[0].topics[1] == bytes32(0));
        assert(logs[0].topics[2] == bytes32(uint256(uint160(address(this)))));
        assert(abi.decode(logs[0].data, (uint256)) == SUPPLY);
        assert(launched.balanceOf(address(this)) == SUPPLY);
        assert(launched.totalSupply() == SUPPLY);
    }

    function test_LaunchDistributionAndPoolTransfersDeliverExactAmounts() public {
        address distributor = address(0xD157);
        address poolManager = address(0x9001);
        assert(token.transfer(distributor, 100_000_000e18));
        assert(token.transfer(poolManager, 800_000_000e18));
        assert(token.transfer(ALICE, 100_000_000e18));
        assert(token.balanceOf(address(this)) == 0);
        assert(token.balanceOf(ALICE) == 100_000_000e18);
        assert(token.balanceOf(poolManager) == 800_000_000e18);
        assert(token.balanceOf(distributor) == 100_000_000e18);

        vm.prank(distributor);
        assert(token.transfer(BOB, 100_000_000e18));
        assert(token.balanceOf(distributor) == 0);
        assert(token.balanceOf(BOB) == 100_000_000e18);

        uint256 amount = 3e18 + 1;
        vm.prank(poolManager);
        assert(token.transfer(BOB, amount));
        assert(token.balanceOf(BOB) == 100_000_000e18 + amount);
        vm.prank(BOB);
        assert(token.transfer(poolManager, amount));
        assert(token.balanceOf(BOB) == 100_000_000e18);
        assert(token.balanceOf(poolManager) == 800_000_000e18);
        assert(token.totalSupply() == SUPPLY);
    }

    function testFuzz_DelegatedTransfersConserveSupply(uint256 allocation, uint256 spend) public {
        allocation %= SUPPLY + 1;
        spend %= allocation + 1;
        assert(token.transfer(ALICE, allocation));

        vm.expectEmit(address(token));
        emit IERC20.Approval(ALICE, SPENDER, allocation);
        vm.prank(ALICE);
        assert(token.approve(SPENDER, allocation));

        vm.expectEmit(address(token));
        emit IERC20.Transfer(ALICE, BOB, spend);
        vm.prank(SPENDER);
        assert(token.transferFrom(ALICE, BOB, spend));

        assert(token.allowance(ALICE, SPENDER) == allocation - spend);
        assert(token.balanceOf(ALICE) == allocation - spend);
        assert(token.balanceOf(BOB) == spend);
        assert(token.balanceOf(SPENDER) == 0);
        assert(token.balanceOf(address(this)) == SUPPLY - allocation);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_ZeroAndSelfTransfersEmitWithoutChangingBalances() public {
        vm.expectEmit(address(token));
        emit IERC20.Transfer(ALICE, BOB, 0);
        vm.prank(ALICE);
        assert(token.transfer(BOB, 0));

        vm.expectEmit(address(token));
        emit IERC20.Transfer(address(this), address(this), SUPPLY);
        assert(token.transfer(address(this), SUPPLY));
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(BOB) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_UnlimitedApprovalCanBeRevoked() public {
        assert(token.approve(SPENDER, type(uint256).max));
        vm.prank(SPENDER);
        assert(token.transferFrom(address(this), ALICE, 1));
        assert(token.allowance(address(this), SPENDER) == type(uint256).max);

        assert(token.approve(SPENDER, 0));
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 0, 1));
        vm.prank(SPENDER);
        token.transferFrom(address(this), ALICE, 1);
        assert(token.allowance(address(this), SPENDER) == 0);
        assert(token.balanceOf(ALICE) == 1);
    }

    function test_DeployerCannotSpendHolderBalanceWithoutApproval() public {
        assert(token.transfer(ALICE, SUPPLY));
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(this), 0, 1));
        token.transferFrom(ALICE, address(this), 1);
        assert(token.balanceOf(ALICE) == SUPPLY);
        vm.prank(ALICE);
        assert(token.transfer(BOB, SUPPLY));
        assert(token.balanceOf(BOB) == SUPPLY);
    }

    function test_ExcessSpendPreservesAllowanceAndBalances() public {
        assert(token.approve(SPENDER, 5));
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 5, 6));
        vm.prank(SPENDER);
        token.transferFrom(address(this), BOB, 6);
        assert(token.allowance(address(this), SPENDER) == 5);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(BOB) == 0);
    }

    function testFuzz_TransferOneUnitOverBalanceReverts(uint256 balance) public {
        balance %= SUPPLY + 1;
        assert(token.transfer(ALICE, balance));
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, ALICE, balance, balance + 1)
        );
        vm.prank(ALICE);
        token.transfer(BOB, balance + 1);
        assert(token.balanceOf(ALICE) == balance);
        assert(token.balanceOf(BOB) == 0);
        assert(token.balanceOf(address(this)) == SUPPLY - balance);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_InsufficientBalanceRollsBackAllowance() public {
        assert(token.approve(SPENDER, SUPPLY + 1));
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(this), SUPPLY, SUPPLY + 1)
        );
        vm.prank(SPENDER);
        token.transferFrom(address(this), BOB, SUPPLY + 1);
        assert(token.allowance(address(this), SPENDER) == SUPPLY + 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(BOB) == 0);
    }

    function test_ZeroReceiverAndSpenderRevert() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        token.transfer(address(0), 1);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0)));
        token.approve(address(0), 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_NeitherDeployerNorHolderCanMintAgain() public {
        assert(token.transfer(ALICE, 1));
        bytes memory request = abi.encodeWithSignature("mint(address,uint256)", ALICE, 1);
        (bool deployerMinted,) = address(token).call(request);
        vm.prank(ALICE);
        (bool holderMinted,) = address(token).call(request);
        assert(!deployerMinted && !holderMinted);
        assert(token.balanceOf(ALICE) == 1);
        assert(token.totalSupply() == SUPPLY);
    }
}
