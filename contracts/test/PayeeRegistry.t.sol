// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {PayeeRegistry} from "../PayeeRegistry.sol";

contract PayeeRegistryTest is Test {
    PayeeRegistry internal reg;
    address internal registrar = makeAddr("registrar");
    address internal stranger = makeAddr("stranger");
    address internal payeeA = makeAddr("payeeA");
    address internal payeeB = makeAddr("payeeB");

    function setUp() public {
        reg = new PayeeRegistry(registrar);
    }

    function test_Constructor_SetsOwnerAndDefaultScoreZero() public view {
        assertEq(reg.owner(), registrar);
        assertEq(reg.scoreOf(payeeA), 0);
    }

    function test_SetScore_OwnerSetsAndEmits() public {
        vm.expectEmit(true, false, false, true, address(reg));
        emit PayeeRegistry.ScoreSet(payeeA, 77);
        vm.prank(registrar);
        reg.setScore(payeeA, 77);
        assertEq(reg.scoreOf(payeeA), 77);
    }

    function test_SetScore_NonOwnerReverts() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        reg.setScore(payeeA, 1);
    }

    function test_SetScores_BatchSetsAllAndEmits() public {
        address[] memory ps = new address[](2);
        uint256[] memory ss = new uint256[](2);
        ps[0] = payeeA;
        ps[1] = payeeB;
        ss[0] = 10;
        ss[1] = 20;
        vm.expectEmit(true, false, false, true, address(reg));
        emit PayeeRegistry.ScoreSet(payeeA, 10);
        vm.expectEmit(true, false, false, true, address(reg));
        emit PayeeRegistry.ScoreSet(payeeB, 20);
        vm.prank(registrar);
        reg.setScores(ps, ss);
        assertEq(reg.scoreOf(payeeA), 10);
        assertEq(reg.scoreOf(payeeB), 20);
    }

    function test_SetScores_RevertsOnLengthMismatchAndTooLargeAndNonOwner() public {
        vm.startPrank(registrar);
        vm.expectRevert(PayeeRegistry.LengthMismatch.selector);
        reg.setScores(new address[](2), new uint256[](1));
        vm.expectRevert(PayeeRegistry.BatchTooLarge.selector);
        reg.setScores(new address[](101), new uint256[](101));
        reg.setScores(new address[](100), new uint256[](100)); // exactly 100 allowed (zero addresses)
        vm.stopPrank();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        reg.setScores(new address[](0), new uint256[](0));
    }

    function test_Ownership_TwoStepTransfer() public {
        vm.prank(registrar);
        reg.transferOwnership(stranger);
        assertEq(reg.owner(), registrar, "still the old owner until accepted");
        vm.prank(stranger);
        reg.acceptOwnership();
        assertEq(reg.owner(), stranger);
        vm.prank(registrar);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, registrar));
        reg.setScore(payeeA, 1);
    }

    function testFuzz_SetScore_Roundtrip(address payee, uint256 score) public {
        vm.prank(registrar);
        reg.setScore(payee, score);
        assertEq(reg.scoreOf(payee), score);
    }
}
