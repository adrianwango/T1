// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

/// @dev Attack scenarios part B: sliding window, expiry/revocation, authority separation, circuit breaker.
contract FlowCapVaultAttackBTest is FlowCapVaultTestBase {
    function _singleTxPolicy() internal view returns (F.Policy memory) {
        // one spend can burn the whole daily cap
        return _p(1_000e6, 1_000e6, 1_000e6, 60, 1000, 0, 0, 0, 0);
    }

    // ----------------------------------------------------------- sliding window
    function test_Window_NoMidnightReset_NoDoubleBurn() public {
        _setPolicy(_singleTxPolicy());
        uint256 t = MIDNIGHT + 1 days - 1; // 23:59:59
        vm.warp(t);
        _spend(1_000e6, _rid(1));
        vm.warp(MIDNIGHT + 1 days + 1); // 00:00:01 next day
        _spendDenied(1e6, _rid(2), F.Reason.DAILY_CAP);
        vm.warp(MIDNIGHT + 1 days + 12 hours);
        _spendDenied(1e6, _rid(3), F.Reason.DAILY_CAP);
        // exactly 24h after the spend: still counted
        vm.warp(t + 24 hours);
        _spendDenied(1e6, _rid(4), F.Reason.DAILY_CAP);
        // spent in the last second of its bucket -> released one second after 24h
        vm.warp(t + 24 hours + 1);
        _spend(1_000e6, _rid(5));
    }

    function test_Window_BucketStartSpend_ReturnsOnlyAfter24h() public {
        _setPolicy(_singleTxPolicy());
        uint256 t = MIDNIGHT + 12 hours; // exact bucket start
        _spend(1_000e6, _rid(1));
        vm.warp(t + 1 hours);
        _spendDenied(1e6, _rid(2), F.Reason.DAILY_CAP);
        vm.warp(t + 24 hours);
        _spendDenied(1e6, _rid(3), F.Reason.DAILY_CAP);
        vm.warp(t + 25 hours - 1);
        _spendDenied(1e6, _rid(4), F.Reason.DAILY_CAP);
        vm.warp(t + 25 hours);
        _spend(1_000e6, _rid(5));
    }

    function test_Window_PartialRelease() public {
        _setPolicy(_p(1_000e6, 1_000e6, 1_000e6, 60, 1000, 0, 0, 0, 0));
        uint256 t = block.timestamp;
        _spend(600e6, _rid(1));
        vm.warp(t + 12 hours);
        _spend(400e6, _rid(2));
        _spendDenied(1e6, _rid(3), F.Reason.DAILY_CAP);
        vm.warp(t + 25 hours);
        (uint256 used,,,,,,,) = vault.usageOf(owner, key);
        assertEq(used, 400e6, "only the first spend aged out");
        _spend(600e6, _rid(4));
        _spendDenied(1e6, _rid(5), F.Reason.DAILY_CAP);
    }

    function test_Window_LongInactivityClearsEverything() public {
        _setPolicy(_singleTxPolicy());
        _spend(1_000e6, _rid(1));
        vm.warp(block.timestamp + 10 days);
        (uint256 used,,,,,,,) = vault.usageOf(owner, key);
        assertEq(used, 0);
        _spend(1_000e6, _rid(2));
    }

    function test_HourBoundary_SameBucketAndAdjacentBucketsAccumulate() public {
        _setPolicy(_p(1_000e6, 1_000e6, 1_000e6, 60, 1000, 0, 0, 0, 0));
        uint256 b = block.timestamp; // bucket start
        _spend(100e6, _rid(1));
        vm.warp(b + 3599);
        _spend(100e6, _rid(2)); // same bucket
        vm.warp(b + 3600);
        _spend(100e6, _rid(3)); // adjacent bucket
        (uint256 used,,,,,,,) = vault.usageOf(owner, key);
        assertEq(used, 300e6);
    }

    function test_HourBoundary_LastSecondOfBucketReleasesAt24hPlus1() public {
        _setPolicy(_singleTxPolicy());
        uint256 t = MIDNIGHT + 12 hours + 3599;
        vm.warp(t);
        _spend(1_000e6, _rid(1));
        vm.warp(t + 24 hours);
        _spendDenied(1e6, _rid(2), F.Reason.DAILY_CAP);
        vm.warp(t + 24 hours + 1);
        _spend(1e6, _rid(3));
    }

    // ----------------------------------------------------------------- expiry
    function test_Expiry_SpendOkUntilExpiryThenDenied() public {
        (F.Policy memory p,,,) = vault.getSession(owner, key);
        vm.warp(p.expiry - 1);
        _spend(1e6, _rid(1));
        vm.warp(p.expiry);
        _spendDenied(1e6, _rid(2), F.Reason.KEY_EXPIRED);
    }

    function test_Expiry_VoucherRejectedAfterExpiry() public {
        (F.Policy memory p,,,) = vault.getSession(owner, key);
        vm.warp(p.expiry);
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        _expectRejected(_rid(1), F.Reason.KEY_EXPIRED);
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 0);
    }

    function test_Expiry_ExpiredSessionCannotBeUpdatedOrReinstated() public {
        (F.Policy memory p,,,) = vault.getSession(owner, key);
        vm.warp(p.expiry);
        F.Policy memory np = _defaultPolicy();
        vm.startPrank(owner);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.updatePolicy(key, np);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key);
        // and the key cannot be re-created
        vm.expectRevert(F.KeyAlreadyUsed.selector);
        vault.createSession(key, np);
        vm.stopPrank();
    }

    // ------------------------------------------------------------- revocation
    function test_Revoked_KeyCannotBeReusedInAnyWay() public {
        vm.startPrank(owner);
        vault.revokeSession(owner, key);
        F.Policy memory np = _defaultPolicy();
        vm.expectRevert(F.KeyAlreadyUsed.selector);
        vault.createSession(key, np);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.updatePolicy(key, np);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key);
        vault.freeze(owner);
        vault.unfreeze();
        vm.stopPrank();
        _spendDenied(1e6, _rid(1), F.Reason.REVOKED);
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(2), bytes32(0));
        _expectRejected(_rid(2), F.Reason.REVOKED);
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 0);
    }

    function test_Revoked_PreSignedVoucherDeadOnRevocation() public {
        F.Voucher memory vo = _v(key, payee, 5e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        vm.prank(owner);
        vault.setGuardian(guardian);
        vm.prank(guardian);
        vault.revokeSession(owner, key);
        _expectRejected(_rid(1), F.Reason.REVOKED);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 0);
    }

    // ------------------------------------------------- session key / guardian
    function test_SessionKey_CannotWithdrawOrAlterOwnerState() public {
        F.Policy memory big = _p(100_000e6, 100_000e6, 100_000e6, 3600, 65535, 0, 0, 0, 0);
        vm.startPrank(key);
        vm.expectRevert(F.InsufficientBalance.selector);
        vault.withdraw(1, key);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.updatePolicy(key, big); // scoped to key's own (non-existent) vault
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(owner);
        vm.expectRevert(F.Unauthorized.selector);
        vault.revokeSession(owner, key);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key);
        // self-service setters only touch the key's own namespace
        vault.setGuardian(key);
        vault.setPayeeAllowed(attacker, true);
        vault.setRegistry(address(1));
        vault.unfreeze();
        vm.stopPrank();

        assertEq(vault.guardian(owner), address(0));
        assertFalse(vault.payeeAllowed(owner, attacker));
        assertEq(vault.registry(owner), address(0));
        assertEq(vault.balanceOf(owner), DEPOSIT);
        assertEq(usdc.balanceOf(key), 0);
        (F.Policy memory p,,,) = vault.getSession(owner, key);
        assertEq(p.maxPerTx, 1_000e6, "owner's policy unchanged");
        // key still cannot pay an unlisted payee and cannot exceed its cap
        uint64 dl = _deadline();
        vm.expectRevert(abi.encodeWithSelector(F.SpendDenied.selector, F.Reason.PAYEE_NOT_ALLOWED));
        vm.prank(key);
        vault.spend(owner, attacker, 1e6, _rid(1), bytes32(0), dl);
        _spendDenied(1_001e6, _rid(2), F.Reason.OVER_PER_TX);
    }

    function test_SessionKey_CannotUnfreezeOwner() public {
        vm.prank(owner);
        vault.freeze(owner);
        vm.prank(key);
        vault.unfreeze();
        assertTrue(vault.frozen(owner));
        _spendDenied(1e6, _rid(1), F.Reason.FROZEN);
    }

    function test_Guardian_CannotWithdrawOrChangePolicyButCanFreezeAndRevoke() public {
        vm.prank(owner);
        vault.setGuardian(guardian);
        F.Policy memory big = _p(100_000e6, 100_000e6, 100_000e6, 3600, 65535, 0, 0, 0, 0);
        vm.startPrank(guardian);
        vm.expectRevert(F.InsufficientBalance.selector);
        vault.withdraw(1, guardian);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.updatePolicy(key, big);
        vault.freeze(owner);
        vault.revokeSession(owner, key);
        vm.stopPrank();
        assertEq(vault.balanceOf(owner), DEPOSIT);
        assertTrue(vault.frozen(owner));
    }

    function test_Guardian_RemovedGuardianLosesPower() public {
        vm.startPrank(owner);
        vault.setGuardian(guardian);
        vault.setGuardian(address(0));
        vm.stopPrank();
        vm.prank(guardian);
        vm.expectRevert(F.Unauthorized.selector);
        vault.freeze(owner);
    }

    // ---------------------------------------------------------- circuit breaker
    function _breakerPolicy(uint8 limit) internal {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 300, 1000, limit, 0, 0, 0));
    }

    function _same(uint256 i, bytes32 ph) internal returns (bool ok, F.Reason r) {
        return _try(key, payee, 1e6, _rid(i), ph, _deadline());
    }

    function test_Breaker_TripsOnRepeatedIdenticalAndPersists() public {
        _breakerPolicy(3);
        bytes32 ph = keccak256("same-payload");
        for (uint256 i = 1; i <= 3; ++i) {
            (bool ok,) = _same(i, ph);
            assertTrue(ok);
        }
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.CircuitBreakerTripped(owner, key, payee, ph);
        (bool ok4,) = _same(4, ph); // trip returns normally (no revert) so state persists
        assertTrue(ok4);
        (,,, bool tripped) = vault.getSession(owner, key);
        assertTrue(tripped, "breaker persisted");
        assertFalse(vault.usedRequest(owner, key, _rid(4)));
        assertEq(usdc.balanceOf(payee), 3e6, "tripping spend moved nothing");

        // everything is now denied, even with a different payload, and also much later
        (bool ok5, F.Reason r5) = _same(5, keccak256("other"));
        assertFalse(ok5);
        assertEq(uint256(r5), uint256(F.Reason.TRIPPED));
        vm.warp(block.timestamp + 3 days);
        (ok5, r5) = _same(6, keccak256("other"));
        assertEq(uint256(r5), uint256(F.Reason.TRIPPED));
        assertEq(usdc.balanceOf(payee), 3e6);
    }

    function test_Breaker_PreviewReportsTripped() public {
        _breakerPolicy(1);
        bytes32 ph = keccak256("x");
        _same(1, ph);
        _same(2, ph); // trips
        assertEq(uint256(vault.previewSpend(owner, key, payee, 1e6, 0, 0)), uint256(F.Reason.TRIPPED));
    }

    function test_Breaker_ReinstateClearsAndRestartsCount() public {
        _breakerPolicy(2);
        bytes32 ph = keccak256("p");
        _same(1, ph);
        _same(2, ph);
        _same(3, ph); // trips
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionReinstated(owner, key);
        vm.prank(owner);
        vault.reinstateSession(key);
        (bool ok,) = _same(4, ph);
        assertTrue(ok);
        (,,, bool tripped) = vault.getSession(owner, key);
        assertFalse(tripped);
        assertEq(usdc.balanceOf(payee), 3e6); // two before the trip + one after reinstating
        // the counter restarted: second ok, third trips again
        (ok,) = _same(5, ph);
        _same(6, ph);
        (,,, tripped) = vault.getSession(owner, key);
        assertTrue(tripped);
    }

    function test_Breaker_OnlyOwnerCanReinstate() public {
        _breakerPolicy(1);
        bytes32 ph = keccak256("p");
        _same(1, ph);
        _same(2, ph);
        vm.prank(key);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key);
        vm.prank(attacker);
        vm.expectRevert(F.SessionNotLive.selector);
        vault.reinstateSession(key);
        (,,, bool tripped) = vault.getSession(owner, key);
        assertTrue(tripped);
    }

    function _isTripped() internal view returns (bool t) {
        (,,, t) = vault.getSession(owner, key);
    }

    function _allowP2() internal returns (address p2) {
        p2 = makeAddr("p2");
        vm.prank(owner);
        vault.setPayeeAllowed(p2, true);
    }

    function test_Breaker_PayeeIsIgnored_DifferentPayeeDoesNotResetCount() public {
        _breakerPolicy(2);
        address p2 = _allowP2();
        bytes32 ph = keccak256("p");
        _same(1, ph);
        _same(2, ph);
        // third use of the same payload trips even though the payee differs
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.CircuitBreakerTripped(owner, key, p2, ph);
        (bool ok,) = _try(key, p2, 1e6, _rid(3), ph, _deadline());
        assertTrue(ok, "trip returns normally");
        assertTrue(_isTripped());
        assertEq(usdc.balanceOf(p2), 0, "tripping spend moved nothing");
        assertFalse(vault.usedRequest(owner, key, _rid(3)));
    }

    function test_Breaker_AlternatingPayeesTrips() public {
        _breakerPolicy(3);
        address p2 = _allowP2();
        bytes32 ph = keccak256("p");
        for (uint256 i = 1; i <= 3; ++i) {
            (bool ok,) = _try(key, i % 2 == 0 ? payee : p2, 1e6, _rid(i), ph, _deadline());
            assertTrue(ok);
            assertFalse(_isTripped());
        }
        (bool ok4,) = _try(key, payee, 1e6, _rid(4), ph, _deadline());
        assertTrue(ok4);
        assertTrue(_isTripped(), "alternating payees must not evade the breaker");
        assertEq(usdc.balanceOf(payee) + usdc.balanceOf(p2), 3e6);
    }

    function test_Breaker_DistinctPayloadsHaveIndependentCounts() public {
        _breakerPolicy(2);
        bytes32 a = keccak256("a");
        bytes32 b = keccak256("b");
        (bool ok,) = _same(1, a);
        assertTrue(ok);
        (ok,) = _same(2, a);
        assertTrue(ok);
        (ok,) = _same(3, b);
        assertTrue(ok);
        (ok,) = _same(4, b);
        assertTrue(ok);
        assertFalse(_isTripped(), "each payload is within its own limit");
        assertEq(usdc.balanceOf(payee), 4e6);
    }

    function test_Breaker_RepeatLimitZeroDisablesIt() public {
        _breakerPolicy(0);
        bytes32 ph = keccak256("p");
        for (uint256 i = 1; i <= 25; ++i) {
            (bool ok,) = _same(i, ph);
            assertTrue(ok);
        }
        assertEq(usdc.balanceOf(payee), 25e6);
    }

    /// Repeats are counted per payloadHash over a 1h horizon: interleaving other payloads does not evade it.
    function test_Breaker_AlternatingPayloadsTrips() public {
        _breakerPolicy(2);
        bytes32 a = keccak256("a");
        bytes32 b = keccak256("b");
        (bool ok,) = _same(1, a);
        assertTrue(ok);
        (ok,) = _same(2, b);
        assertTrue(ok);
        (ok,) = _same(3, a);
        assertTrue(ok);
        (ok,) = _same(4, b);
        assertTrue(ok);
        assertFalse(_isTripped(), "both at the limit, not over");
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.CircuitBreakerTripped(owner, key, payee, a);
        (ok,) = _same(5, a); // third "a" despite interleaved "b"
        assertTrue(ok, "trip returns normally");
        assertTrue(_isTripped(), "alternating payloads must not evade the breaker");
        assertEq(usdc.balanceOf(payee), 4e6);
    }

    function test_Breaker_ManyInterleavedPayloadsStillTrips() public {
        _breakerPolicy(3);
        bytes32 a = keccak256("a");
        uint256 rid = 1;
        for (uint256 i; i < 3; ++i) {
            (bool ok,) = _same(rid++, a);
            assertTrue(ok);
            (ok,) = _same(rid++, keccak256(abi.encode("noise", i)));
            assertTrue(ok);
        }
        assertFalse(_isTripped());
        _same(rid++, a);
        assertTrue(_isTripped());
    }

    function test_Breaker_ReinstateClearsAllPayloadHistory() public {
        _breakerPolicy(2);
        bytes32 a = keccak256("a");
        bytes32 b = keccak256("b");
        _same(1, a);
        _same(2, a);
        _same(3, b);
        _same(4, b);
        // reinstate while not tripped still bumps the epoch and clears history
        vm.prank(owner);
        vault.reinstateSession(key);
        uint256 rid = 5;
        for (uint256 i; i < 2; ++i) {
            (bool ok,) = _same(rid++, a);
            assertTrue(ok);
            (ok,) = _same(rid++, b);
            assertTrue(ok);
        }
        assertFalse(_isTripped(), "history was cleared by reinstate");
        _same(rid++, b);
        assertTrue(_isTripped());
        // trip again and reinstate once more: a fresh budget is available again
        vm.prank(owner);
        vault.reinstateSession(key);
        assertFalse(_isTripped());
        (bool ok2,) = _same(rid++, b);
        assertTrue(ok2);
        (ok2,) = _same(rid++, b);
        assertTrue(ok2);
        assertFalse(_isTripped());
    }

    function test_Breaker_PreviewDoesNotPredictRepeatTripButStaysOkBelowLimit() public view {
        // previewSpend has no payloadHash input; with a clean session it returns NONE
        assertEq(uint256(vault.previewSpend(owner, key, payee, 1e6, 0, 0)), uint256(F.Reason.NONE));
    }

    function test_Breaker_TripsForVouchersAndStopsRestOfBatch() public {
        _breakerPolicy(2);
        bytes32 ph = keccak256("v");
        F.Voucher[] memory vs = new F.Voucher[](4);
        bytes[] memory sigs = new bytes[](4);
        for (uint256 i; i < 4; ++i) {
            vs[i] = _v(key, payee, 1e6, _rid(i), ph);
            sigs[i] = _sign(keyPk, vs[i]);
        }
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.CircuitBreakerTripped(owner, key, payee, ph);
        _expectRejected(_rid(2), F.Reason.BREAKER_TRIPPED);
        _expectRejected(_rid(3), F.Reason.TRIPPED);
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
        assertEq(usdc.balanceOf(payee), 2e6);
        (,,, bool tripped) = vault.getSession(owner, key);
        assertTrue(tripped);
    }
}
