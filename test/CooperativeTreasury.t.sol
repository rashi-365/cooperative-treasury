// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { CooperativeTreasury } from "../src/CooperativeTreasury.sol";
import { Test } from "forge-std/Test.sol";

contract CooperativeTreasuryTest is Test {
    CooperativeTreasury public treasury;

    address public admin = makeAddr("admin");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public charlie = makeAddr("charlie");
    address public stranger = makeAddr("stranger");

    function setUp() public {
        treasury = new CooperativeTreasury(admin);

        vm.startPrank(admin);

        // Alice initially owns 100%.
        treasury.addInitialMember(alice);

        // Add Bob with 40%, taken from Alice.
        treasury.addMember(bob, 4000, alice);

        vm.stopPrank();

        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(charlie, 100 ether);
        vm.deal(stranger, 100 ether);
    }

    // =============================================================
    // TEST 1
    // Shares are read from an on-chain, updatable member table.
    // =============================================================

    function test_01_SharesAreDynamicAndReadFromStorage() public {
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        assertEq(treasury.pendingWithdrawals(alice), 6 ether);

        assertEq(treasury.pendingWithdrawals(bob), 4 ether);

        // Change shares after deployment.
        vm.startPrank(admin);

        address[] memory memberAccounts = new address[](2);

        memberAccounts[0] = alice;
        memberAccounts[1] = bob;

        uint256[] memory shares = new uint256[](2);

        shares[0] = 7000;
        shares[1] = 3000;

        treasury.updateShares(memberAccounts, shares);

        vm.stopPrank();

        // New payment uses the UPDATED shares.
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        assertEq(treasury.pendingWithdrawals(alice), 13 ether);

        assertEq(treasury.pendingWithdrawals(bob), 7 ether);

        (uint256 aliceShare, bool aliceActive) = treasury.getMember(alice);

        (uint256 bobShare, bool bobActive) = treasury.getMember(bob);

        assertEq(aliceShare, 7000);
        assertTrue(aliceActive);

        assertEq(bobShare, 3000);
        assertTrue(bobActive);
    }

    // =============================================================
    // TEST 2
    // Payouts reach only currently registered members.
    //
    // Also covers joining and leaving mid-cycle.
    // =============================================================

    function test_02_OnlyCurrentMembersReceiveFuturePayments() public {
        // Payment #1:
        // Alice = 60%
        // Bob   = 40%
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        assertEq(treasury.pendingWithdrawals(alice), 6 ether);

        assertEq(treasury.pendingWithdrawals(bob), 4 ether);

        // Charlie joins with 20%.
        // His share comes from Alice.
        vm.prank(admin);

        treasury.addMember(charlie, 2000, alice);

        // New shares:
        // Alice   = 40%
        // Bob     = 40%
        // Charlie = 20%

        (uint256 aliceShare, bool aliceActive) = treasury.getMember(alice);

        (uint256 bobShare, bool bobActive) = treasury.getMember(bob);

        (uint256 charlieShare, bool charlieActive) = treasury.getMember(charlie);

        assertEq(aliceShare, 4000);
        assertTrue(aliceActive);

        assertEq(bobShare, 4000);
        assertTrue(bobActive);

        assertEq(charlieShare, 2000);
        assertTrue(charlieActive);

        // Payment #2.
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        // Alice: 6 + 4 = 10 ETH
        // Bob:   4 + 4 = 8 ETH
        // Charlie: 2 ETH
        assertEq(treasury.pendingWithdrawals(alice), 10 ether);

        assertEq(treasury.pendingWithdrawals(bob), 8 ether);

        assertEq(treasury.pendingWithdrawals(charlie), 2 ether);

        // Charlie leaves.
        // His 20% goes to Bob.
        vm.prank(admin);

        treasury.removeMember(charlie, bob);

        (uint256 removedShare, bool removedActive) = treasury.getMember(charlie);

        assertEq(removedShare, 0);
        assertFalse(removedActive);

        (uint256 newBobShare, bool newBobActive) = treasury.getMember(bob);

        assertEq(newBobShare, 6000);
        assertTrue(newBobActive);

        // Payment #3.
        //
        // Alice   = 40%
        // Bob     = 60%
        // Charlie = 0%
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        assertEq(treasury.pendingWithdrawals(alice), 14 ether);

        assertEq(treasury.pendingWithdrawals(bob), 14 ether);

        // Charlie does NOT receive the new payment.
        // His previous 2 ETH remains withdrawable.
        assertEq(treasury.pendingWithdrawals(charlie), 2 ether);
    }

    // =============================================================
    // TEST 3
    // Member add/remove/update is admin-gated.
    // =============================================================

    function test_03_MemberManagementIsAdminGated() public {
        vm.startPrank(stranger);

        vm.expectRevert();
        treasury.addMember(charlie, 1000, alice);

        vm.expectRevert();
        treasury.removeMember(bob, alice);

        address[] memory memberAccounts = new address[](2);

        memberAccounts[0] = alice;
        memberAccounts[1] = bob;

        uint256[] memory shares = new uint256[](2);

        shares[0] = 5000;
        shares[1] = 5000;

        vm.expectRevert();
        treasury.updateShares(memberAccounts, shares);

        vm.stopPrank();

        // Admin can add a member.
        vm.prank(admin);

        treasury.addMember(charlie, 1000, alice);

        (, bool active) = treasury.getMember(charlie);

        assertTrue(active);
    }

    // =============================================================
    // TEST 4
    // Members withdraw their own share.
    // =============================================================

    function test_04_UsesPullPaymentPattern() public {
        uint256 aliceBefore = alice.balance;
        uint256 bobBefore = bob.balance;

        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        // Payment creates internal credit.
        assertEq(treasury.pendingWithdrawals(alice), 6 ether);

        assertEq(treasury.pendingWithdrawals(bob), 4 ether);

        // No automatic transfer happened.
        assertEq(alice.balance, aliceBefore);

        assertEq(bob.balance, bobBefore);

        // Alice withdraws her own balance.
        vm.prank(alice);
        treasury.withdraw();

        assertEq(alice.balance, aliceBefore + 6 ether);

        assertEq(treasury.pendingWithdrawals(alice), 0);

        // Bob still hasn't been paid.
        assertEq(bob.balance, bobBefore);

        assertEq(treasury.pendingWithdrawals(bob), 4 ether);
    }

    // =============================================================
    // TEST 5
    // Rounding remainder is accounted for.
    // =============================================================

    function test_05_RoundingRemainderIsCarriedForward() public {
        // 1 wei split 60/40:
        //
        // Alice = 0
        // Bob   = 0
        // Remainder = 1 wei
        vm.prank(stranger);
        treasury.deposit{ value: 1 wei }();

        assertEq(treasury.pendingWithdrawals(alice), 0);

        assertEq(treasury.pendingWithdrawals(bob), 0);

        assertEq(treasury.carriedRemainder(), 1 wei);

        // Next payment:
        //
        // 1 wei payment
        // + 1 wei carried remainder
        // = 2 wei
        //
        // Alice = 1 wei
        // Bob   = 0 wei
        // Remainder = 1 wei
        vm.prank(stranger);
        treasury.deposit{ value: 1 wei }();

        assertEq(treasury.pendingWithdrawals(alice), 1 wei);

        assertEq(treasury.pendingWithdrawals(bob), 0);

        assertEq(treasury.carriedRemainder(), 1 wei);
    }

    // =============================================================
    // TEST 6
    // Active shares always equal 10,000.
    // =============================================================

    function test_06_TotalSharesAlwaysEqualTenThousand() public {
        assertEq(treasury.totalActiveShares(), 10_000);

        // Add Charlie with 20%.
        vm.prank(admin);

        treasury.addMember(charlie, 2000, alice);

        assertEq(treasury.totalActiveShares(), 10_000);

        (uint256 aliceShare,) = treasury.getMember(alice);

        (uint256 bobShare,) = treasury.getMember(bob);

        (uint256 charlieShare,) = treasury.getMember(charlie);

        assertEq(aliceShare, 4000);
        assertEq(bobShare, 4000);
        assertEq(charlieShare, 2000);

        // Remove Charlie and give his share to Bob.
        vm.prank(admin);

        treasury.removeMember(charlie, bob);

        assertEq(treasury.totalActiveShares(), 10_000);

        (uint256 finalAliceShare,) = treasury.getMember(alice);

        (uint256 finalBobShare,) = treasury.getMember(bob);

        assertEq(finalAliceShare, 4000);
        assertEq(finalBobShare, 6000);

        // Invalid total must revert.
        address[] memory memberAccounts = new address[](2);

        memberAccounts[0] = alice;
        memberAccounts[1] = bob;

        uint256[] memory invalidShares = new uint256[](2);

        invalidShares[0] = 5000;
        invalidShares[1] = 4000;

        vm.prank(admin);

        vm.expectRevert(CooperativeTreasury.SharesMustEqualTotal.selector);

        treasury.updateShares(memberAccounts, invalidShares);
    }

    // =============================================================
    // TEST 7
    // No double withdrawal.
    // =============================================================

    function test_07_CannotWithdrawSamePayoutTwice() public {
        vm.prank(stranger);
        treasury.deposit{ value: 10 ether }();

        uint256 aliceBefore = alice.balance;

        vm.prank(alice);
        treasury.withdraw();

        assertEq(alice.balance, aliceBefore + 6 ether);

        assertEq(treasury.pendingWithdrawals(alice), 0);

        // Second withdrawal must revert.
        vm.prank(alice);

        vm.expectRevert(CooperativeTreasury.NothingToWithdraw.selector);

        treasury.withdraw();

        // No second payment occurred.
        assertEq(alice.balance, aliceBefore + 6 ether);
    }

    // =============================================================
    // TEST 8
    // No credentials are required by the contract.
    // =============================================================

    function test_08_NoCredentialsAreRequiredByContract() public {
        assertEq(
            treasury.getRoleAdmin(treasury.COOPERATIVE_ADMIN_ROLE()), treasury.DEFAULT_ADMIN_ROLE()
        );

        assertTrue(treasury.hasRole(treasury.COOPERATIVE_ADMIN_ROLE(), admin));
    }
}
