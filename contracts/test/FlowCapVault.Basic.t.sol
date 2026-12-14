// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

/// @dev Deployment, deposits/withdrawals, fee admin, guardian/freeze/revoke, session CRUD, direct spend happy path.
contract FlowCapVaultBasicTest is FlowCapVaultTestBase {
    // ------------------------------------------------------------ deployment
    function test_Constructor_StoresImmutables() public view {
        assertEq(address(vault.usdc()), address(usdc));
        assertEq(vault.feeAdmin(), feeAdmin);
        assertEq(vault.minDirectSpend(), MIN_DIRECT);
        assertEq(vault.feeBps(), 0);
        assertEq(vault.balanceOf(owner), DEPOSIT);
    }

    function test_Constructor_RevertsZeroToken() public {
        vm.expectRevert(F.InvalidAddress.selector);
        new F(MockERC20Alias(address(0)), feeAdmin, 0);
    }

    function test_DomainSeparator_MatchesEip712Layout() public view {
        assertEq(vault.domainSeparator(), _domain(block.chainid, address(vault)));
    }

    // -------------------------------------------------------- deposit/withdraw
    function test_Deposit_CreditsAndEmits() public {
        usdc.mint(attacker, 50e6);
        vm.startPrank(attacker);
        usdc.approve(address(vault), 50e6);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.Deposited(attacker, attacker, 50e6);
        vault.deposit(50e6);
        vm.stopPrank();
        assertEq(vault.balanceOf(attacker), 50e6);
        assertEq(usdc.balanceOf(address(vault)), DEPOSIT + 50e6);
    }

    function test_DepositFor_CreditsBeneficiaryAndEmits() public {
        usdc.mint(attacker, 50e6);
        vm.startPrank(attacker);
        usdc.approve(address(vault), 50e6);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.Deposited(owner, attacker, 50e6);
        vault.depositFor(owner, 50e6);
        vm.stopPrank();
        assertEq(vault.balanceOf(owner), DEPOSIT + 50e6);
        assertEq(vault.balanceOf(attacker), 0);
    }

    function test_DepositFor_RevertsZeroOwner() public {
        vm.prank(owner);
        vm.expectRevert(F.InvalidAddress.selector);
        vault.depositFor(address(0), 1e6);
    }

    function test_Deposit_RevertsWithoutAllowance() public {
        usdc.mint(attacker, 1e6);
        vm.prank(attacker);
        vm.expectRevert();
        vault.deposit(1e6);
    }

    function test_Withdraw_SendsAndEmits() public {
        address to = makeAddr("to");
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.Withdrawn(owner, to, 40e6);
        vm.prank(owner);
        vault.withdraw(40e6, to);
        assertEq(usdc.balanceOf(to), 40e6);
        assertEq(vault.balanceOf(owner), DEPOSIT - 40e6);
    }

    function test_Withdraw_RevertsOverBalance() public {
        vm.prank(owner);
        vm.expectRevert(F.InsufficientBalance.selector);
        vault.withdraw(DEPOSIT + 1, owner);
    }

    function test_Withdraw_RevertsZeroRecipient() public {
        vm.prank(owner);
        vm.expectRevert(F.InvalidAddress.selector);
        vault.withdraw(1, address(0));
    }

    function test_Withdraw_CannotTouchOthersBalance() public {
        vm.prank(attacker);
        vm.expectRevert(F.InsufficientBalance.selector);
        vault.withdraw(1, attacker);
        assertEq(vault.balanceOf(owner), DEPOSIT);
    }

    // --------------------------------------------------------------- fee admin
    function test_SetFee_AdminSetsAndEmits() public {
        vm.expectEmit(false, false, false, true, address(vault));
        emit F.FeeSet(50, feeRecipient);
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient);
        assertEq(vault.feeBps(), 50);
        assertEq(vault.feeRecipient(), feeRecipient);
    }

    function test_SetFee_NonAdminReverts() public {
        vm.prank(attacker);
        vm.expectRevert(F.Unauthorized.selector);
        vault.setFee(50, feeRecipient);
        vm.prank(owner);
        vm.expectRevert(F.Unauthorized.selector);
        vault.setFee(50, feeRecipient);
    }

    function test_SetFee_RevertsAboveHalfPercent() public {
        vm.startPrank(feeAdmin);
        vm.expectRevert(F.InvalidFee.selector);
        vault.setFee(51, feeRecipient);
        vm.expectRevert(F.InvalidFee.selector);
        vault.setFee(100, feeRecipient); // former 1% cap is now rejected
        vm.expectRevert(F.InvalidFee.selector);
        vault.setFee(type(uint16).max, feeRecipient);
        vm.stopPrank();
        assertEq(vault.feeBps(), 0);
    }

    function test_SetFee_AcceptsExactlyHalfPercent() public {
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient);
        assertEq(vault.feeBps(), 50);
        vm.prank(feeAdmin);
        vault.setFee(49, feeRecipient);
        assertEq(vault.feeBps(), 49);
    }

    function testFuzz_SetFee_CapIs50Bps(uint16 bps) public {
        vm.prank(feeAdmin);
        if (bps > 50) vm.expectRevert(F.InvalidFee.selector);
        vault.setFee(bps, feeRecipient);
        if (bps <= 50) assertEq(vault.feeBps(), bps);
        else assertEq(vault.feeBps(), 0);
    }

    // ----------------------------- guardian zero-address cannot freeze / revoke
    function test_Freeze_ZeroAddressCannotFreezeWhenNoGuardianSet() public {
        assertEq(vault.guardian(owner), address(0));
        vm.prank(address(0));
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(owner);
        assertFalse(vault.frozen(owner));
    }

    function test_RevokeSession_ZeroAddressCannotRevokeWhenNoGuardianSet() public {
        assertEq(vault.guardian(owner), address(0));
        vm.prank(address(0));
        vm.expectRevert(F.Unauthorized.selector);
        vault.revokeSession(owner, key);
        (, , bool revoked,) = vault.getSession(owner, key);
        assertFalse(revoked);
    }

    function test_Freeze_ZeroOwnerWithNoGuardianRejectsZeroCaller() public {
        // owner == address(0) has an unset (zero) guardian; the zero caller is the "owner" itself here,
        // but any non-zero stranger must still be rejected.
        vm.prank(attacker);
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(address(0));
    }

    function test_Freeze_RemovedGuardianCannotFreezeOrRevoke() public {
        vm.startPrank(owner);
        vault.setGuardian(guardian);
        vault.setGuardian(address(0));
        vm.stopPrank();
        vm.startPrank(guardian);
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(owner);
        vm.expectRevert(F.Unauthorized.selector);
        vault.revokeSession(owner, key);
        vm.stopPrank();
    }

    function test_SetFee_RevertsNonZeroBpsWithZeroRecipient() public {
        vm.prank(feeAdmin);
        vm.expectRevert(F.InvalidFee.selector);
        vault.setFee(10, address(0));
    }

    function test_SetFee_ZeroBpsZeroRecipientAllowed() public {
        vm.startPrank(feeAdmin);
        vault.setFee(10, feeRecipient);
        vault.setFee(0, address(0));
        vm.stopPrank();
        assertEq(vault.feeBps(), 0);
    }

    // ---------------------------------------------- guardian / freeze / revoke
    function test_SetGuardian_SetsAndEmits() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit F.GuardianSet(owner, guardian);
        vm.prank(owner);
        vault.setGuardian(guardian);
        assertEq(vault.guardian(owner), guardian);
    }

    function test_Freeze_OwnerFreezesAndEmits() public {
        vm.expectEmit(true, false, false, true, address(vault));
        emit F.Frozen(owner, owner);
        vm.prank(owner);
        vault.freeze(owner);
        assertTrue(vault.frozen(owner));
        _spendDenied(1e6, _rid(1), F.Reason.FROZEN);
    }

    function test_Freeze_GuardianFreezes() public {
        vm.prank(owner);
        vault.setGuardian(guardian);
        vm.expectEmit(true, false, false, true, address(vault));
        emit F.Frozen(owner, guardian);
        vm.prank(guardian);
        vault.freeze(owner);
        assertTrue(vault.frozen(owner));
    }

    function test_Freeze_StrangerReverts() public {
        vm.prank(attacker);
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(owner);
        assertFalse(vault.frozen(owner));
    }

    function test_Unfreeze_OwnerRestoresSpending() public {
        vm.startPrank(owner);
        vault.freeze(owner);
        vm.expectEmit(true, false, false, true, address(vault));
        emit F.Unfrozen(owner);
        vault.unfreeze();
        vm.stopPrank();
        assertFalse(vault.frozen(owner));
        _spend(1e6, _rid(1));
    }

    function test_Unfreeze_GuardianCannotUnfreezeOwner() public {
        vm.startPrank(owner);
        vault.setGuardian(guardian);
        vault.freeze(owner);
        vm.stopPrank();
        vm.prank(guardian);
        vault.unfreeze();
        assertTrue(vault.frozen(owner), "guardian unfreeze must not affect owner");
    }

    function test_Withdraw_WorksWhileFrozen() public {
        vm.startPrank(owner);
        vault.freeze(owner);
        vault.withdraw(DEPOSIT, owner);
        vm.stopPrank();
        assertEq(vault.balanceOf(owner), 0);
    }

    function test_RevokeSession_OwnerRevokesAndEmits() public {
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionRevoked(owner, key, owner);
        vm.prank(owner);
        vault.revokeSession(owner, key);
        (, bool exists, bool revoked,) = vault.getSession(owner, key);
        assertTrue(exists);
        assertTrue(revoked);
        _spendDenied(1e6, _rid(1), F.Reason.REVOKED);
    }

    function test_RevokeSession_GuardianRevokes() public {
        vm.prank(owner);
        vault.setGuardian(guardian);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionRevoked(owner, key, guardian);
        vm.prank(guardian);
        vault.revokeSession(owner, key);
        _spendDenied(1e6, _rid(1), F.Reason.REVOKED);
    }

    function test_RevokeSession_StrangerAndKeyRevert() public {
        vm.prank(attacker);
        vm.expectRevert(F.Unauthorized.selector);
        vault.revokeSession(owner, key);
        vm.prank(key);
        vm.expectRevert(F.Unauthorized.selector);
        vault.revokeSession(owner, key);
    }

    function test_RevokeSession_UnknownKeyReverts() public {
        vm.prank(owner);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.revokeSession(owner, key2);
    }

    // ------------------------------------------------------------ session CRUD
    function test_CreateSession_StoresPolicyAndEmits() public {
        F.Policy memory p = _p(10e6, 100e6, 50e6, 600, 5, 3, 1, 0, 7);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionCreated(owner, key2, p);
        vm.prank(owner);
        vault.createSession(key2, p);
        (F.Policy memory got, bool exists, bool revoked, bool tripped) = vault.getSession(owner, key2);
        assertTrue(exists);
        assertFalse(revoked);
        assertFalse(tripped);
        assertEq(got.maxPerTx, 10e6);
        assertEq(got.dailyCap, 100e6);
        assertEq(got.velocityWindow, 600);
        assertEq(got.repeatLimit, 3);
        assertEq(got.mode, 1);
        assertEq(got.registryMinScore, 7);
    }

    function test_CreateSession_RevertsZeroKeyAndSelf() public {
        F.Policy memory p = _defaultPolicy();
        vm.startPrank(owner);
        vm.expectRevert(F.InvalidAddress.selector);
        vault.createSession(address(0), p);
        vm.expectRevert(F.InvalidAddress.selector);
        vault.createSession(owner, p);
        vm.stopPrank();
    }

    function test_CreateSession_RevertsDuplicateKey() public {
        F.Policy memory p = _defaultPolicy();
        vm.prank(owner);
        vm.expectRevert(F.KeyAlreadyUsed.selector);
        vault.createSession(key, p);
    }

    function test_CreateSession_InvalidPolicies() public {
        F.Policy memory p;
        vm.startPrank(owner);

        p = _defaultPolicy(); p.maxPerTx = 0;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.maxPerTx = p.dailyCap + 1;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityCap = 0;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityCap = p.dailyCap + 1;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityWindow = 59;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityWindow = 3660;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityWindow = 90;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.velocityMaxTx = 0;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.mode = 3;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.sandboxDailyCap = p.dailyCap + 1;
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        p = _defaultPolicy(); p.expiry = uint64(block.timestamp);
        vm.expectRevert(F.InvalidPolicy.selector); vault.createSession(key2, p);
        vm.stopPrank();
    }

    function test_CreateSession_AcceptsBoundaryPolicy() public {
        F.Policy memory p = _p(100e6, 100e6, 100e6, 3600, 1, 0, 2, 100e6, 0);
        vm.prank(owner);
        vault.createSession(key2, p);
        p = _p(1, 1, 1, 60, 1, 0, 0, 0, 0);
        vm.prank(owner);
        vault.createSession(attacker, p);
    }

    function test_UpdatePolicy_UpdatesEmitsAndKeepsHistory() public {
        _spend(500e6, _rid(1));
        F.Policy memory p = _p(600e6, 600e6, 600e6, 300, 1000, 0, 0, 0, 0);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionUpdated(owner, key, p);
        _setPolicy(p);
        // history survives the update: only 100e6 of the new 600e6 daily cap is left
        (uint256 dailyUsed,,,, uint256 total,,,) = vault.usageOf(owner, key);
        assertEq(dailyUsed, 500e6);
        assertEq(total, 500e6);
        _spendDenied(200e6, _rid(2), F.Reason.DAILY_CAP);
        _spend(100e6, _rid(3));
    }

    function test_UpdatePolicy_RevertsUnknownKeyAndInvalidPolicy() public {
        F.Policy memory p = _defaultPolicy();
        vm.startPrank(owner);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.updatePolicy(key2, p);
        p.maxPerTx = 0;
        vm.expectRevert(F.InvalidPolicy.selector);
        vault.updatePolicy(key, p);
        vm.stopPrank();
    }

    function test_ReinstateSession_EmitsAndRevertsForUnknown() public {
        vm.startPrank(owner);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionReinstated(owner, key);
        vault.reinstateSession(key);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key2);
        vm.stopPrank();
    }

    function test_SetPayeeAllowed_And_SetRegistry_EmitAndStore() public {
        address p2 = makeAddr("p2");
        vm.startPrank(owner);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.PayeeAllowed(owner, p2, true);
        vault.setPayeeAllowed(p2, true);
        vm.expectEmit(true, false, false, true, address(vault));
        emit F.RegistrySet(owner, address(0xBEEF));
        vault.setRegistry(address(0xBEEF));
        assertEq(vault.registry(owner), address(0xBEEF));
        vault.setRegistry(address(0));
        vm.stopPrank();
        assertTrue(vault.payeeAllowed(owner, p2));
        (bool wl,) = vault.payeeStatus(owner, p2);
        assertTrue(wl);
    }

    // ------------------------------------------------------- direct spend
    function test_Spend_HappyPath_MovesFundsRecordsUsageEmits() public {
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 25e6, 0, _rid(1), bytes32(0), false, false);
        _spend(25e6, _rid(1));
        assertEq(usdc.balanceOf(payee), 25e6);
        assertEq(vault.balanceOf(owner), DEPOSIT - 25e6);
        assertEq(usdc.balanceOf(address(vault)), DEPOSIT - 25e6);
        assertTrue(vault.usedRequest(owner, key, _rid(1)));
        (uint256 d, uint256 vel, uint256 vtx, uint256 sb, uint256 tot,,,) = vault.usageOf(owner, key);
        assertEq(d, 25e6);
        assertEq(vel, 25e6);
        assertEq(vtx, 1);
        assertEq(sb, 0);
        assertEq(tot, 25e6);
    }

    function test_Spend_BelowDirectMinReverts() public {
        _spendDenied(MIN_DIRECT - 1, _rid(1), F.Reason.BELOW_DIRECT_MIN);
        _spend(MIN_DIRECT, _rid(2));
    }

    function test_Spend_ZeroAmountDenied() public {
        _spendDenied(0, _rid(1), F.Reason.BELOW_DIRECT_MIN);
    }

    function test_Spend_OverPerTxAndInsufficientBalance() public {
        _spendDenied(1_000e6 + 1, _rid(1), F.Reason.OVER_PER_TX);
        vm.prank(owner);
        vault.withdraw(DEPOSIT - 5e6, owner);
        _spendDenied(6e6, _rid(2), F.Reason.INSUFFICIENT_BALANCE);
        _spend(5e6, _rid(3));
    }

    function test_Spend_UnknownSessionDenied() public {
        uint64 dl = _deadline();
        vm.expectRevert(abi.encodeWithSelector(F.SpendDenied.selector, F.Reason.NO_SESSION));
        vm.prank(attacker);
        vault.spend(owner, payee, 1e6, _rid(1), bytes32(0), dl);
    }
}

// import alias helper: a typed-zero token for the constructor test
import {MockERC20 as MockERC20Alias} from "../test-helpers/MockERC20.sol";
