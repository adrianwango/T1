// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

contract FlowCapVaultFuzzTest is FlowCapVaultTestBase {
    // default policy: maxPerTx 1_000e6, dailyCap 5_000e6

    function testFuzz_Spend_AmountAgainstPerTxCap(uint256 amount) public {
        amount = bound(amount, MIN_DIRECT, 3_000e6);
        F.Reason pre = vault.previewSpend(owner, key, payee, amount, 0, 0);
        (bool ok, F.Reason r) = _try(amount, _rid(1));
        assertEq(uint256(pre), uint256(r), "preview consistent");
        if (amount <= 1_000e6) {
            assertTrue(ok);
            assertEq(usdc.balanceOf(payee), amount);
            assertEq(vault.balanceOf(owner), DEPOSIT - amount);
        } else {
            assertEq(uint256(r), uint256(F.Reason.OVER_PER_TX));
            assertEq(usdc.balanceOf(payee), 0);
            assertEq(vault.balanceOf(owner), DEPOSIT);
        }
    }

    /// Smurfing: any sequence of spends in < 24h can never move more than the daily cap.
    function testFuzz_Smurfing_NeverExceedsDailyCap(uint256 seed, uint8 count, uint16 gap) public {
        count = uint8(bound(count, 1, 80));
        gap = uint16(bound(gap, 0, 600));
        uint256 t0 = block.timestamp;
        for (uint256 i; i < count; ++i) {
            uint256 amt = bound(uint256(keccak256(abi.encode(seed, i))), MIN_DIRECT, 1_000e6);
            vm.warp(t0 + i * gap);
            _try(amt, _rid(i));
            assertLe(usdc.balanceOf(payee), 5_000e6, "daily cap breached");
        }
        (uint256 daily,,,,,,,) = vault.usageOf(owner, key);
        assertEq(daily, usdc.balanceOf(payee));
    }

    /// Spend at an arbitrary time; the allowance is not back before 24h, and is fully back after 25h.
    function testFuzz_Window_AllowanceNeverReturnsBefore24h(uint256 startOffset, uint256 early, uint256 late) public {
        _setPolicy(_p(1_000e6, 1_000e6, 1_000e6, 60, 1000, 0, 0, 0, 0));
        startOffset = bound(startOffset, 0, 5 days);
        early = bound(early, 0, 24 hours);
        late = bound(late, 25 hours, 10 days);
        uint256 t = block.timestamp + startOffset;
        vm.warp(t);
        _spend(1_000e6, _rid(1));
        vm.warp(t + early);
        (bool ok, F.Reason r) = _try(MIN_DIRECT, _rid(2));
        assertFalse(ok, "double burn inside 24h");
        assertEq(uint256(r), uint256(F.Reason.DAILY_CAP));
        vm.warp(t + late);
        _spend(1_000e6, _rid(3));
    }

    function testFuzz_Velocity_NeverBeatsWindowCap(uint256 amount, uint8 windowMinutes, uint256 dt) public {
        uint32 win = uint32(bound(windowMinutes, 1, 60)) * 60;
        _setPolicy(_p(500e6, 5_000e6, 500e6, win, 1000, 0, 0, 0, 0));
        amount = bound(amount, MIN_DIRECT, 500e6);
        dt = bound(dt, 0, uint256(win)); // anywhere within the window
        uint256 t = block.timestamp;
        _spend(500e6, _rid(1));
        vm.warp(t + dt);
        (bool ok,) = _try(amount, _rid(2));
        assertFalse(ok, "velocity cap bypassed within the window");
        vm.warp(t + uint256(win) + 60);
        (ok,) = _try(amount, _rid(3));
        assertTrue(ok, "released after window + one bucket");
    }

    function testFuzz_Fee_Math(uint16 bps, uint256 amount) public {
        bps = uint16(bound(bps, 0, 50));
        amount = bound(amount, MIN_DIRECT, 1_000e6);
        vm.prank(feeAdmin);
        vault.setFee(bps, feeRecipient);
        _spend(amount, _rid(1));
        uint256 fee = amount * bps / 10_000;
        assertEq(usdc.balanceOf(feeRecipient), fee);
        assertEq(usdc.balanceOf(payee), amount - fee);
        assertEq(usdc.balanceOf(payee) + usdc.balanceOf(feeRecipient), amount, "no dust lost");
        assertEq(vault.balanceOf(owner), DEPOSIT - amount);
        assertLe(fee * 200, amount, "fee never above 0.5%");
    }

    function testFuzz_Deadline_OnlyNowToOneHourAccepted(uint64 dl) public {
        dl = uint64(bound(dl, block.timestamp - 1 days, block.timestamp + 1 days));
        (bool ok, F.Reason r) = _try(key, payee, 1e6, _rid(1), bytes32(0), dl);
        bool valid = dl >= block.timestamp && dl - block.timestamp <= 1 hours;
        assertEq(ok, valid);
        if (!valid) assertEq(uint256(r), uint256(F.Reason.DEADLINE));
    }

    function testFuzz_Preview_MatchesOutcomeAfterRandomHistory(uint256 a1, uint256 a2, uint256 a3, uint256 dt) public {
        _setPolicy(_p(400e6, 1_000e6, 700e6, 300, 3, 0, 0, 0, 0));
        a1 = bound(a1, MIN_DIRECT, 400e6);
        a2 = bound(a2, MIN_DIRECT, 400e6);
        a3 = bound(a3, MIN_DIRECT, 500e6);
        dt = bound(dt, 0, 2 hours);
        _try(a1, _rid(1));
        _try(a2, _rid(2));
        vm.warp(block.timestamp + dt);
        F.Reason pre = vault.previewSpend(owner, key, payee, a3, 0, 0);
        (bool ok, F.Reason r) = _try(a3, _rid(3));
        assertEq(uint256(pre), uint256(r), "preview must predict the real outcome");
        assertEq(ok, pre == F.Reason.NONE);
    }

    function testFuzz_DepositWithdraw_RoundTrip(uint256 amount, address to) public {
        vm.assume(to != address(0) && to != address(vault) && to != owner && to != payee);
        amount = bound(amount, 0, DEPOSIT);
        vm.prank(owner);
        vault.withdraw(amount, to);
        assertEq(usdc.balanceOf(to), amount);
        assertEq(vault.balanceOf(owner), DEPOSIT - amount);
        assertEq(usdc.balanceOf(address(vault)), DEPOSIT - amount);
    }

    function testFuzz_SessionKey_CannotWithdrawAnyAmount(uint256 amount, address to) public {
        vm.assume(to != address(0));
        amount = bound(amount, 1, type(uint128).max);
        vm.prank(key);
        vm.expectRevert(F.InsufficientBalance.selector);
        vault.withdraw(amount, to);
    }
}
