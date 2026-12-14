// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

/// @dev PAYLOAD_REQUIRED and the two-aligned-hour-bucket repeat breaker.
contract FlowCapVaultBreakerTest is FlowCapVaultTestBase {
    uint256 internal n;
    uint8 internal constant PAYLOAD_REQUIRED_CODE = 20;

    function _policy(uint8 limit) internal {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 300, 1000, limit, 0, 0, 0));
    }

    /// @dev Start of the current aligned hour bucket.
    function _hb() internal view returns (uint256) {
        return (block.timestamp / 1 hours) * 1 hours;
    }

    /// @dev One direct 1-USDC spend of `ph`; returns true if it settled.
    function _use(bytes32 ph) internal returns (bool ok) {
        (ok,) = _try(key, payee, 1e6, _rid(++n), ph, _deadline());
    }

    function _uses(bytes32 ph, uint256 count) internal {
        for (uint256 i; i < count; ++i) {
            assertTrue(_use(ph), "use should be allowed");
            assertFalse(_tripped(), "must not be tripped");
        }
    }

    function _tripped() internal view returns (bool t) {
        (,,, t) = vault.getSession(owner, key);
    }

    function _expectTrip(bytes32 ph) internal {
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.CircuitBreakerTripped(owner, key, payee, ph);
    }

    // ------------------------------------------------------- PAYLOAD_REQUIRED
    function test_PayloadRequired_DirectSpendReverts() public {
        _policy(1);
        uint64 dl = _deadline();
        vm.expectRevert(abi.encodeWithSelector(F.SpendDenied.selector, F.Reason.PAYLOAD_REQUIRED));
        vm.prank(key);
        vault.spend(owner, payee, 1e6, _rid(1), bytes32(0), dl);
        assertFalse(vault.usedRequest(owner, key, _rid(1)));
        assertFalse(_tripped());
        assertEq(usdc.balanceOf(payee), 0);
    }

    function test_PayloadRequired_ReasonIsAppendedAtEnd() public pure {
        assertEq(uint256(F.Reason.PAYLOAD_REQUIRED), uint256(PAYLOAD_REQUIRED_CODE));
        assertEq(uint256(F.Reason.BELOW_DIRECT_MIN), 19);
    }

    function test_PayloadRequired_VoucherEmitsRejected() public {
        _policy(2);
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SpendRejected(owner, key, _rid(1), PAYLOAD_REQUIRED_CODE);
        _settleOne(vo, _sign(keyPk, vo));
        assertFalse(vault.usedRequest(owner, key, _rid(1)));
        assertEq(usdc.balanceOf(payee), 0);
        assertFalse(_tripped());
        // the same request id remains usable with a real payload
        F.Voucher memory ok = _v(key, payee, 1e6, _rid(1), keccak256("p"));
        _settleOne(ok, _sign(keyPk, ok));
        assertEq(usdc.balanceOf(payee), 1e6);
    }

    function test_PayloadRequired_ZeroHashDoesNotCountAsRepeat() public {
        _policy(1);
        for (uint256 i; i < 5; ++i) {
            (bool ok, F.Reason r) = _try(key, payee, 1e6, _rid(++n), bytes32(0), _deadline());
            assertFalse(ok);
            assertEq(uint256(r), uint256(F.Reason.PAYLOAD_REQUIRED));
        }
        assertFalse(_tripped());
        assertTrue(_use(keccak256("real")), "full budget still available");
    }

    function test_PayloadRequired_ZeroHashAcceptedWhenRepeatLimitZero() public {
        _policy(0);
        for (uint256 i; i < 30; ++i) {
            assertTrue(_use(bytes32(0)));
        }
        assertFalse(_tripped());
        assertEq(usdc.balanceOf(payee), 30e6);
    }

    function test_PayloadRequired_VoucherZeroHashAcceptedWhenRepeatLimitZero() public {
        _policy(0);
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 1e6);
        assertTrue(vault.usedRequest(owner, key, _rid(1)));
    }

    function test_PayloadRequired_AppliesAfterPolicyUpdate() public {
        assertTrue(_use(bytes32(0)), "limit 0: zero hash fine");
        _policy(5);
        (bool ok, F.Reason r) = _try(key, payee, 1e6, _rid(++n), bytes32(0), _deadline());
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYLOAD_REQUIRED));
        _policy(0);
        assertTrue(_use(bytes32(0)), "limit back to 0: zero hash fine again");
    }

    function test_PayloadRequired_CheckedBeforeReplayAndUsage() public {
        _policy(3);
        bytes32 ph = keccak256("p");
        assertTrue(_use(ph)); // consumes _rid(1)
        // replayed request id + zero hash -> PAYLOAD_REQUIRED, not REPLAY
        (bool ok, F.Reason r) = _try(key, payee, 1e6, _rid(1), bytes32(0), _deadline());
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYLOAD_REQUIRED));
        // over per-tx + zero hash -> PAYLOAD_REQUIRED, not OVER_PER_TX
        (ok, r) = _try(key, payee, 101e6, _rid(50), bytes32(0), _deadline());
        assertEq(uint256(r), uint256(F.Reason.PAYLOAD_REQUIRED));
        // and over per-tx with a payload still reports OVER_PER_TX
        (ok, r) = _try(key, payee, 101e6, _rid(51), ph, _deadline());
        assertEq(uint256(r), uint256(F.Reason.OVER_PER_TX));
    }

    function test_PayloadRequired_SessionStateReasonsTakePrecedence() public {
        _policy(1);
        vm.prank(owner);
        vault.freeze(owner);
        (bool ok, F.Reason r) = _try(key, payee, 1e6, _rid(1), bytes32(0), _deadline());
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.FROZEN));
    }

    function test_PayloadRequired_DirectFloorCheckedFirst() public {
        _policy(1);
        uint64 dl = _deadline();
        vm.expectRevert(abi.encodeWithSelector(F.SpendDenied.selector, F.Reason.BELOW_DIRECT_MIN));
        vm.prank(key);
        vault.spend(owner, payee, MIN_DIRECT - 1, _rid(1), bytes32(0), dl);
    }

    // ------------------------------------------------- two-bucket repeat count
    function test_Breaker_SameBucketTripsAtLimitPlusOne() public {
        _policy(2);
        bytes32 ph = keccak256("p");
        _uses(ph, 2);
        _expectTrip(ph);
        assertTrue(_use(ph), "trip returns normally");
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 2e6);
    }

    /// The old fixed-window flaw: 1 use just before the boundary + uses right after.
    function test_Breaker_BoundaryStraddleTripsAtFourthOccurrence() public {
        _policy(3);
        bytes32 ph = keccak256("straddle");
        vm.warp(_hb() + 1 hours - 1); // last second of the bucket
        _uses(ph, 1);
        vm.warp(block.timestamp + 1); // first second of the next bucket
        assertEq(block.timestamp % 1 hours, 0);
        _uses(ph, 2); // 2nd and 3rd occurrence: still within the limit
        _expectTrip(ph);
        assertTrue(_use(ph)); // 4th occurrence within 2 seconds
        assertTrue(_tripped(), "boundary straddle must not evade the breaker");
        assertEq(usdc.balanceOf(payee), 3e6);
        assertFalse(vault.usedRequest(owner, key, _rid(4)));
    }

    function test_Breaker_StraddleMostUsesBeforeBoundary() public {
        _policy(3);
        bytes32 ph = keccak256("straddle2");
        vm.warp(_hb() + 1 hours - 30);
        _uses(ph, 3);
        vm.warp(_hb() + 1 hours); // next bucket
        _expectTrip(ph);
        assertTrue(_use(ph));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 3e6);
    }

    function test_Breaker_PreviousBucketStillCountsNearEndOfNextBucket() public {
        _policy(2);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 10);
        _uses(ph, 2);
        vm.warp(_hb() + 2 hours - 1); // last second of the NEXT bucket (almost 2h later)
        assertTrue(_use(ph));
        assertTrue(_tripped(), "previous bucket is retained for its whole successor");
        assertEq(usdc.balanceOf(payee), 2e6);
    }

    function test_Breaker_PreviousBucketCountsTowardNewBucketBudget() public {
        _policy(3);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 100);
        _uses(ph, 2);
        vm.warp(_hb() + 1 hours + 100);
        _uses(ph, 1); // 2 prev + 0 cur + 1 = 3
        assertTrue(_use(ph)); // 2 + 1 + 1 = 4 > 3
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 3e6);
    }

    function test_Breaker_HistoryTwoBucketsAgoNoLongerCounts() public {
        _policy(2);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 10);
        _uses(ph, 2);
        vm.warp(_hb() + 2 hours); // bucket + 2, nothing in bucket + 1
        _uses(ph, 2);
        assertEq(usdc.balanceOf(payee), 4e6);
        _expectTrip(ph);
        assertTrue(_use(ph)); // third in the new window
        assertTrue(_tripped());
    }

    function test_Breaker_OnlyImmediatelyPrecedingBucketIsCarried() public {
        _policy(2);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 10);
        _uses(ph, 2); // bucket B: 2 uses
        vm.warp(_hb() + 3 hours + 5); // B+3: a gap > 1 bucket
        _uses(ph, 2); // not affected by B
        vm.warp(_hb() + 1 hours + 5); // B+4: prev (2 uses in B+3) counts
        assertTrue(_use(ph));
        assertTrue(_tripped());
    }

    function test_Breaker_ConsecutiveBucketsRollForward() public {
        _policy(3);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 10);
        _uses(ph, 1); // B: 1
        vm.warp(_hb() + 1 hours + 10);
        _uses(ph, 1); // B+1: prev 1, cur 1 -> eff 2
        vm.warp(_hb() + 1 hours + 10);
        // B+2: prev = B+1's 1, cur 0 -> B's use is gone: two more allowed (1+0+1, 1+1+1), third trips
        _uses(ph, 2);
        assertTrue(_use(ph));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 4e6);
    }

    function test_Breaker_PayloadsHaveIndependentBucketCounts() public {
        _policy(2);
        bytes32 a = keccak256("a");
        bytes32 b = keccak256("b");
        vm.warp(_hb() + 1 hours - 1);
        _uses(a, 2);
        vm.warp(block.timestamp + 1);
        _uses(b, 2); // b has no history even though a does
        assertFalse(_tripped());
        assertTrue(_use(a)); // a: 2 prev + 0 + 1 > 2
        assertTrue(_tripped());
    }

    // ------------------------------------------------------ reinstate & epochs
    function test_Reinstate_ClearsBucketHistoryAcrossBoundary() public {
        _policy(2);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 1 hours - 1);
        _uses(ph, 2);
        vm.warp(block.timestamp + 1);
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SessionReinstated(owner, key);
        vm.prank(owner);
        vault.reinstateSession(key); // clears history even though not tripped
        _uses(ph, 2); // would trip on the first without the reset
        assertTrue(_use(ph));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 4e6);
    }

    function test_Reinstate_AfterStraddleTripGivesFreshBudget() public {
        _policy(3);
        bytes32 ph = keccak256("p");
        vm.warp(_hb() + 1 hours - 1);
        _uses(ph, 1);
        vm.warp(block.timestamp + 1);
        _uses(ph, 2);
        assertTrue(_use(ph));
        assertTrue(_tripped());
        vm.prank(owner);
        vault.reinstateSession(key);
        assertFalse(_tripped());
        _uses(ph, 3);
        assertTrue(_use(ph));
        assertTrue(_tripped());
    }

    function test_UpdatePolicy_RetainsRepeatHistory() public {
        _policy(0);
        bytes32 ph = keccak256("p");
        _uses(ph, 10); // limit 0 never trips
        assertFalse(_tripped());
        _policy(2); // history is retained by updatePolicy
        assertTrue(_use(ph));
        assertTrue(_tripped(), "10 prior uses in this hour exceed the new limit of 2");
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    // --------------------------------------------------------------- vouchers
    function test_Breaker_VoucherStraddleTrips() public {
        _policy(2);
        bytes32 ph = keccak256("v");
        vm.warp(_hb() + 1 hours - 1);
        F.Voucher memory v0 = _v(key, payee, 1e6, _rid(0), ph);
        F.Voucher memory v1;
        _settleOne(v0, _sign(keyPk, v0));
        vm.warp(block.timestamp + 1);
        v1 = _v(key, payee, 1e6, _rid(1), ph);
        _settleOne(v1, _sign(keyPk, v1));
        assertFalse(_tripped());
        F.Voucher memory v2 = _v(key, payee, 1e6, _rid(2), ph);
        _expectTrip(ph);
        _expectRejected(_rid(2), F.Reason.BREAKER_TRIPPED);
        _settleOne(v2, _sign(keyPk, v2));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), 2e6);
    }

    // ------------------------------------------------------------------- fuzz
    function testFuzz_Breaker_StraddleAlwaysTripsAtLimitPlusOne(uint8 limitSeed, uint8 beforeSeed, uint16 offBefore, uint16 offAfter)
        public
    {
        uint256 limit = bound(limitSeed, 1, 20);
        uint256 before_ = bound(beforeSeed, 1, limit);
        _policy(uint8(limit));
        bytes32 ph = keccak256("fuzz");
        uint256 off = bound(offBefore, 1, 1 hours); // seconds before the boundary
        vm.warp(_hb() + 1 hours - off);
        _uses(ph, before_);
        vm.warp(_hb() + 1 hours + bound(offAfter, 0, 1 hours - 1));
        _uses(ph, limit - before_);
        assertTrue(_use(ph));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), limit * 1e6);
    }

    function testFuzz_Breaker_TwoBucketsAheadForgetsHistory(uint8 limitSeed, uint32 gap) public {
        uint256 limit = bound(limitSeed, 1, 20);
        _policy(uint8(limit));
        bytes32 ph = keccak256("fuzz");
        _uses(ph, limit);
        vm.warp(_hb() + 2 hours + bound(gap, 0, 20 days));
        _uses(ph, limit);
        assertTrue(_use(ph));
        assertTrue(_tripped());
        assertEq(usdc.balanceOf(payee), limit * 2 * 1e6);
    }
}
