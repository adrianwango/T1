// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

/// @dev Attack scenarios part A: replay, deadline abuse, velocity attack, smurfing.
contract FlowCapVaultAttackATest is FlowCapVaultTestBase {
    // ------------------------------------------------------------------ replay
    function test_Replay_DirectSameRequestIdReverts() public {
        _spend(10e6, _rid(1));
        _spendDenied(10e6, _rid(1), F.Reason.REPLAY);
        assertEq(usdc.balanceOf(payee), 10e6, "paid exactly once");
        assertEq(vault.balanceOf(owner), DEPOSIT - 10e6);
    }

    function test_Replay_VoucherSameRequestIdRejected() public {
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 10e6);
        _expectRejected(_rid(1), F.Reason.REPLAY);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 10e6, "voucher replay must not pay twice");
        assertEq(vault.balanceOf(owner), DEPOSIT - 10e6);
    }

    function test_Replay_SameVoucherTwiceInOneBatch() public {
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        F.Voucher[] memory vs = new F.Voucher[](2);
        bytes[] memory sigs = new bytes[](2);
        vs[0] = vo;
        vs[1] = vo;
        sigs[0] = sig;
        sigs[1] = sig;
        _expectRejected(_rid(1), F.Reason.REPLAY);
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    function test_Replay_DirectThenVoucherSameRequestId() public {
        _spend(10e6, _rid(1));
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        _expectRejected(_rid(1), F.Reason.REPLAY);
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    function test_Replay_VoucherThenDirectSameRequestId() public {
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        _settleOne(vo, _sign(keyPk, vo));
        _spendDenied(10e6, _rid(1), F.Reason.REPLAY);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    function test_Replay_RejectedVoucherDoesNotBurnRequestId() public {
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        vm.prank(owner);
        vault.freeze(owner);
        _expectRejected(_rid(1), F.Reason.FROZEN);
        _settleOne(vo, sig);
        assertFalse(vault.usedRequest(owner, key, _rid(1)));
        vm.prank(owner);
        vault.unfreeze();
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 10e6);
        assertTrue(vault.usedRequest(owner, key, _rid(1)));
    }

    function test_Replay_RequestIdsAreScopedPerKey() public {
        vm.prank(owner);
        vault.createSession(key2, _defaultPolicy());
        _spend(1e6, _rid(1));
        vm.prank(key2);
        vault.spend(owner, payee, 1e6, _rid(1), bytes32(0), _deadline());
        assertEq(usdc.balanceOf(payee), 2e6);
    }

    // ---------------------------------------------------------------- deadline
    function test_Deadline_BoundariesDirect() public {
        uint256 n = block.timestamp;
        bool ok;
        F.Reason r;
        (ok, r) = _try(key, payee, 1e6, _rid(1), bytes32(0), uint64(n));
        assertTrue(ok, "deadline == now is valid");
        (ok, r) = _try(key, payee, 1e6, _rid(2), bytes32(0), uint64(n - 1));
        assertEq(uint256(r), uint256(F.Reason.DEADLINE), "expired");
        (ok, r) = _try(key, payee, 1e6, _rid(3), bytes32(0), uint64(n + 1 hours));
        assertTrue(ok, "exactly 1h ahead is valid");
        (ok, r) = _try(key, payee, 1e6, _rid(4), bytes32(0), uint64(n + 1 hours + 1));
        assertEq(uint256(r), uint256(F.Reason.DEADLINE), "too long");
        (ok, r) = _try(key, payee, 1e6, _rid(5), bytes32(0), type(uint64).max);
        assertEq(uint256(r), uint256(F.Reason.DEADLINE), "max deadline (no overflow)");
        assertEq(usdc.balanceOf(payee), 2e6);
    }

    function test_Deadline_VoucherExpiredAndTooLongRejected() public {
        F.Voucher memory expired = _v(key, payee, 1e6, _rid(1), bytes32(0));
        expired.deadline = uint64(block.timestamp - 1);
        F.Voucher memory longDl = _v(key, payee, 1e6, _rid(2), bytes32(0));
        longDl.deadline = uint64(block.timestamp + 1 hours + 1);
        F.Voucher[] memory vs = new F.Voucher[](2);
        bytes[] memory sigs = new bytes[](2);
        vs[0] = expired;
        vs[1] = longDl;
        sigs[0] = _sign(keyPk, expired);
        sigs[1] = _sign(keyPk, longDl);
        _expectRejected(_rid(1), F.Reason.DEADLINE);
        _expectRejected(_rid(2), F.Reason.DEADLINE);
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
        assertEq(usdc.balanceOf(payee), 0);
    }

    function test_Deadline_VoucherCannotBeUsedAfterItExpires() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        skip(601);
        _expectRejected(_rid(1), F.Reason.DEADLINE);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 0);
    }

    // ---------------------------------------------------------- velocity attack
    /// 40 spends within 2 seconds; the tx-count cap (10) must stop the burst.
    function test_Velocity_40SpendsIn2Seconds_BlockedByTxCountCap() public {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 60, 10, 0, 0, 0, 0));
        uint256 t0 = block.timestamp;
        uint256 okCount;
        for (uint256 i; i < 40; ++i) {
            vm.warp(t0 + i / 20); // 2 seconds total
            (bool ok, F.Reason r) = _try(1e6, _rid(i));
            if (ok) {
                ++okCount;
            } else {
                assertEq(uint256(r), uint256(F.Reason.VELOCITY_TX_LIMIT));
            }
        }
        assertEq(okCount, 10);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    /// 40 spends within 2 seconds; the velocity amount cap (100e6) must stop the burst.
    function test_Velocity_40SpendsIn2Seconds_BlockedByAmountCap() public {
        _setPolicy(_p(100e6, 5_000e6, 100e6, 60, 1000, 0, 0, 0, 0));
        uint256 t0 = block.timestamp;
        uint256 okCount;
        for (uint256 i; i < 40; ++i) {
            vm.warp(t0 + i / 20);
            (bool ok, F.Reason r) = _try(10e6, _rid(i));
            if (ok) {
                ++okCount;
            } else {
                assertEq(uint256(r), uint256(F.Reason.VELOCITY_CAP));
            }
        }
        assertEq(okCount, 10);
        assertEq(usdc.balanceOf(payee), 100e6);
    }

    function test_Velocity_VoucherBurstAlsoBlocked() public {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 60, 5, 0, 0, 0, 0));
        F.Voucher[] memory vs = new F.Voucher[](20);
        bytes[] memory sigs = new bytes[](20);
        for (uint256 i; i < 20; ++i) {
            vs[i] = _v(key, payee, 1e6, _rid(i), bytes32(0));
            sigs[i] = _sign(keyPk, vs[i]);
        }
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
        assertEq(usdc.balanceOf(payee), 5e6);
    }

    function test_Velocity_BucketEdge_Window60_AmountCap() public {
        _setPolicy(_p(100e6, 5_000e6, 100e6, 60, 1000, 0, 0, 0, 0));
        uint256 t0 = block.timestamp + 59; // last second of a 60s bucket
        vm.warp(t0);
        _spend(100e6, _rid(1));
        vm.warp(t0 + 60); // next-next-1 -> still inside the bucketed horizon
        _spendDenied(1e6, _rid(2), F.Reason.VELOCITY_CAP);
        vm.warp(t0 + 61); // new bucket index = old + 2 -> released
        _spend(100e6, _rid(3));
    }

    function test_Velocity_BucketEdge_Window60_TxCap() public {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 60, 1, 0, 0, 0, 0));
        uint256 t0 = block.timestamp + 59;
        vm.warp(t0);
        _spend(1e6, _rid(1));
        vm.warp(t0 + 60);
        _spendDenied(1e6, _rid(2), F.Reason.VELOCITY_TX_LIMIT);
        vm.warp(t0 + 61);
        _spend(1e6, _rid(3));
    }

    function test_Velocity_Window3600_NeverShorterThanRequested() public {
        _setPolicy(_p(100e6, 5_000e6, 100e6, 3600, 1000, 0, 0, 0, 0));
        uint256 t0 = block.timestamp; // start of a minute bucket
        _spend(100e6, _rid(1));
        vm.warp(t0 + 3600);
        _spendDenied(1e6, _rid(2), F.Reason.VELOCITY_CAP);
        vm.warp(t0 + 3659);
        _spendDenied(1e6, _rid(3), F.Reason.VELOCITY_CAP);
        vm.warp(t0 + 3660);
        _spend(100e6, _rid(4));
    }

    function test_Velocity_ShrinkingWindowViaUpdateReleasesOldHistory() public {
        _setPolicy(_p(100e6, 5_000e6, 100e6, 3600, 1000, 0, 0, 0, 0));
        _spend(100e6, _rid(1));
        skip(30 minutes);
        _spendDenied(1e6, _rid(2), F.Reason.VELOCITY_CAP);
        _setPolicy(_p(100e6, 5_000e6, 100e6, 60, 1000, 0, 0, 0, 0));
        _spend(100e6, _rid(3));
    }

    function test_Velocity_GrowingWindowViaUpdateDoesNotLoseHistory() public {
        _setPolicy(_p(100e6, 5_000e6, 100e6, 60, 1000, 0, 0, 0, 0));
        _spend(100e6, _rid(1));
        skip(5 minutes);
        _setPolicy(_p(100e6, 5_000e6, 100e6, 3600, 1000, 0, 0, 0, 0));
        _spendDenied(1e6, _rid(2), F.Reason.VELOCITY_CAP);
    }

    // ---------------------------------------------------------------- smurfing
    function test_Smurfing_ManySmallSpendsStopAtDailyCap() public {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 3600, 65535, 0, 0, 0, 0));
        uint256 t0 = block.timestamp;
        for (uint256 i; i < 151; ++i) {
            vm.warp(t0 + i);
            _spend(33e6, _rid(i));
        }
        assertEq(usdc.balanceOf(payee), 4_983e6);
        _spendDenied(33e6, _rid(1000), F.Reason.DAILY_CAP);
        _spend(17e6, _rid(1001)); // exactly the remainder
        assertEq(usdc.balanceOf(payee), 5_000e6);
        _spendDenied(1, _rid(1002) , F.Reason.BELOW_DIRECT_MIN); // dust floor for direct spends
        _spendDenied(MIN_DIRECT, _rid(1003), F.Reason.DAILY_CAP);
        // 23h later every early bucket is still counted
        vm.warp(t0 + 23 hours);
        _spendDenied(MIN_DIRECT, _rid(1004), F.Reason.DAILY_CAP);
        // 25h after the last smurf spend everything has been released
        vm.warp(t0 + 151 + 25 hours);
        _spend(100e6, _rid(1005));
    }

    function test_Smurfing_MicroVouchersCountAgainstDailyCap() public {
        // micropayments are allowed through vouchers but still consume the daily cap
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 3600, 65535, 0, 0, 0, 0));
        F.Voucher[] memory vs = new F.Voucher[](50);
        bytes[] memory sigs = new bytes[](50);
        for (uint256 i; i < 50; ++i) {
            vs[i] = _v(key, payee, 1, _rid(i), bytes32(0));
            sigs[i] = _sign(keyPk, vs[i]);
        }
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
        assertEq(usdc.balanceOf(payee), 50);
        (uint256 d,,,,,,,) = vault.usageOf(owner, key);
        assertEq(d, 50);
    }
}
