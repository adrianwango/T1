// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {PayeeRegistry} from "../PayeeRegistry.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

contract RevertingRegistry {
    function scoreOf(address) external pure returns (uint256) {
        revert("broken");
    }
}

contract GarbageRegistry {
    fallback() external {
        assembly {
            return(0, 1)
        }
    }
}

/// @dev Whitelist / registry / sandbox modes and previewSpend consistency.
contract FlowCapVaultModesTest is FlowCapVaultTestBase {
    PayeeRegistry internal reg;
    address internal registrar = makeAddr("registrar");
    address internal stranger = makeAddr("stranger"); // never whitelisted

    function setUp() public override {
        super.setUp();
        reg = new PayeeRegistry(registrar);
    }

    function _mode(uint8 mode, uint128 sandboxCap, uint256 minScore) internal {
        _setPolicy(_p(1_000e6, 5_000e6, 5_000e6, 300, 1000, 0, mode, sandboxCap, minScore));
    }

    function _toStranger(uint256 amt, bytes32 rid) internal returns (bool, F.Reason) {
        return _try(key, stranger, amt, rid, bytes32(0), _deadline());
    }

    // ------------------------------------------------------- whitelist (mode 0)
    function test_Mode0_OnlyWhitelistedPayees() public {
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        vm.prank(owner);
        vault.setPayeeAllowed(stranger, true);
        (ok,) = _toStranger(1e6, _rid(2));
        assertTrue(ok);
        vm.prank(owner);
        vault.setPayeeAllowed(stranger, false);
        (ok, r) = _toStranger(1e6, _rid(3));
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    function test_Mode0_RegistryScoreIsIgnored() public {
        vm.prank(registrar);
        reg.setScore(stranger, 1000);
        vm.prank(owner);
        vault.setRegistry(address(reg));
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    function test_Whitelist_IsPerOwner() public {
        // another owner's whitelist does not authorise payees for this owner
        vm.prank(attacker);
        vault.setPayeeAllowed(stranger, true);
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    // -------------------------------------------------------- registry (mode 1)
    function test_Mode1_RegistryScoreThreshold() public {
        _mode(1, 0, 50);
        vm.prank(owner);
        vault.setRegistry(address(reg));
        vm.startPrank(registrar);
        reg.setScore(stranger, 49);
        vm.stopPrank();
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED), "below threshold");
        vm.prank(registrar);
        reg.setScore(stranger, 50);
        (ok,) = _toStranger(1e6, _rid(2));
        assertTrue(ok, "at threshold");
        assertEq(usdc.balanceOf(stranger), 1e6);
        (bool wl, uint256 score) = vault.payeeStatus(owner, stranger);
        assertFalse(wl);
        assertEq(score, 50);
    }

    function test_Mode1_NoRegistryDeniesUnlisted_WhitelistStillWorks() public {
        _mode(1, 0, 0);
        (, F.Reason r) = _toStranger(1e6, _rid(1));
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        _spend(1e6, _rid(2)); // whitelisted payee
    }

    function test_Mode1_ZeroMinScoreAcceptsUncuratedWhenRegistryAvailable() public {
        _mode(1, 0, 0);
        vm.prank(owner);
        vault.setRegistry(address(reg));
        (bool ok,) = _toStranger(1e6, _rid(1));
        assertTrue(ok);
    }

    function test_Mode1_RevertingRegistryFailsClosedEvenWithZeroMinScore() public {
        _mode(1, 0, 0);
        vm.prank(owner);
        vault.setRegistry(address(new RevertingRegistry()));
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        (bool wl, uint256 score) = vault.payeeStatus(owner, stranger);
        assertFalse(wl);
        assertEq(score, 0);
    }

    /// A registry that returns malformed data (or has no code) should "fail closed" like a reverting one.
    function test_Mode1_GarbageRegistryFailsClosed() public {
        _mode(1, 0, 0);
        vm.prank(owner);
        vault.setRegistry(address(new GarbageRegistry()));
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    function test_Mode1_EoaRegistryFailsClosed() public {
        _mode(1, 0, 0);
        vm.prank(owner);
        vault.setRegistry(makeAddr("not-a-contract"));
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        // a broken registry must not brick the whitelisted path
        _spend(1e6, _rid(2));
    }

    function test_Mode1_NoCodeRegistry_PreviewAndStatusDoNotRevert() public {
        _mode(1, 0, 0);
        address eoa = makeAddr("not-a-contract");
        vm.prank(owner);
        vault.setRegistry(eoa);
        assertEq(eoa.code.length, 0);
        assertEq(
            uint256(vault.previewSpend(owner, key, stranger, 1e6, 0, 0)),
            uint256(F.Reason.PAYEE_NOT_ALLOWED)
        );
        (bool wl, uint256 score) = vault.payeeStatus(owner, stranger);
        assertFalse(wl);
        assertEq(score, 0);
        // whitelisted payee is still previewed as allowed
        assertEq(uint256(vault.previewSpend(owner, key, payee, 1e6, 0, 0)), uint256(F.Reason.NONE));
        (wl, score) = vault.payeeStatus(owner, payee);
        assertTrue(wl);
        assertEq(score, 0);
    }

    function test_Mode1_PrecompileAddressRegistryFailsClosed() public {
        // address(1) (ecrecover precompile) reports no code => treated as unavailable, no revert
        _mode(1, 0, 0);
        vm.prank(owner);
        vault.setRegistry(address(1));
        assertEq(uint256(vault.previewSpend(owner, key, stranger, 1e6, 0, 0)), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        (, uint256 score) = vault.payeeStatus(owner, stranger);
        assertEq(score, 0);
        (bool ok, F.Reason r) = _toStranger(1e6, _rid(1));
        assertFalse(ok);
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    function test_Mode2_NoCodeRegistry_FallsBackToSandbox() public {
        _mode(2, 100e6, 0);
        vm.prank(owner);
        vault.setRegistry(makeAddr("not-a-contract"));
        // unavailable registry => unlisted payee is not approved => sandboxed, not blocked
        (bool ok,) = _toStranger(60e6, _rid(1));
        assertTrue(ok);
        (,,, uint256 sandbox,,,,) = vault.usageOf(owner, key);
        assertEq(sandbox, 60e6);
        (, F.Reason r) = _toStranger(50e6, _rid(2));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP));
    }

    function test_Mode1_RegistryWithCodeThenZeroedRegistry_FailsClosed() public {
        _mode(1, 0, 0);
        vm.startPrank(owner);
        vault.setRegistry(address(reg));
        vm.stopPrank();
        (bool ok,) = _toStranger(1e6, _rid(1));
        assertTrue(ok, "live registry accepts zero-min-score stranger");
        vm.prank(owner);
        vault.setRegistry(address(0));
        (, F.Reason r) = _toStranger(1e6, _rid(2));
        assertEq(uint256(r), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        assertEq(uint256(vault.previewSpend(owner, key, stranger, 1e6, 0, 0)), uint256(F.Reason.PAYEE_NOT_ALLOWED));
    }

    // --------------------------------------------------------- sandbox (mode 2)
    function test_Mode2_SandboxCapEnforcedForUnlistedPayees() public {
        _mode(2, 100e6, 0);
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, stranger, 60e6, 0, _rid(1), bytes32(0), false, true);
        (bool ok,) = _toStranger(60e6, _rid(1));
        assertTrue(ok);
        (, F.Reason r) = _toStranger(50e6, _rid(2));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP));
        (ok,) = _toStranger(40e6, _rid(3));
        assertTrue(ok);
        (, r) = _toStranger(1e6 , _rid(4));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP));
        (uint256 daily,,, uint256 sandbox,,,,) = vault.usageOf(owner, key);
        assertEq(sandbox, 100e6);
        assertEq(daily, 100e6, "sandboxed spends also count against the daily cap");
    }

    function test_Mode2_SandboxCapZeroBlocksUnlisted() public {
        _mode(2, 0, 0);
        (, F.Reason r) = _toStranger(1e6, _rid(1));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP));
    }

    function test_Mode2_WhitelistedAndRegistryApprovedAreNotSandboxed() public {
        _mode(2, 10e6, 5);
        vm.prank(owner);
        vault.setRegistry(address(reg));
        // whitelisted payee: large spend, sandbox untouched
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 500e6, 0, _rid(1), bytes32(0), false, false);
        _spend(500e6, _rid(1));
        // registry-approved stranger: not sandboxed either
        vm.prank(registrar);
        reg.setScore(stranger, 5);
        (bool ok,) = _toStranger(500e6, _rid(2));
        assertTrue(ok);
        (,,, uint256 sandbox,,,,) = vault.usageOf(owner, key);
        assertEq(sandbox, 0);
        // unknown payee is still sandboxed under the 10e6 cap
        address nobody = makeAddr("nobody");
        (ok,) = _try(key, nobody, 11e6, _rid(3), bytes32(0), _deadline());
        assertFalse(ok);
        (ok,) = _try(key, nobody, 10e6, _rid(4), bytes32(0), _deadline());
        assertTrue(ok);
    }

    function test_Mode2_SandboxAllowanceReturnsAfterWindow() public {
        _mode(2, 100e6, 0);
        (bool ok,) = _toStranger(100e6, _rid(1));
        assertTrue(ok);
        (, F.Reason r) = _toStranger(1e6, _rid(2));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP));
        skip(24 hours);
        (, r) = _toStranger(1e6, _rid(3));
        assertEq(uint256(r), uint256(F.Reason.SANDBOX_CAP), "still within 24h");
        skip(1 hours);
        (ok,) = _toStranger(1e6, _rid(4));
        assertTrue(ok);
    }

    function test_Mode2_DailyCapStillBindsSandbox() public {
        _setPolicy(_p(1_000e6, 1_000e6, 1_000e6, 300, 1000, 0, 2, 1_000e6, 0));
        _spend(900e6, _rid(1)); // whitelisted payee eats the daily cap
        (, F.Reason r) = _toStranger(200e6, _rid(2));
        assertEq(uint256(r), uint256(F.Reason.DAILY_CAP));
    }

    // -------------------------------------------------- previewSpend consistency
    function _assertPreviewMatches(uint256 amt, bytes32 rid) internal {
        F.Reason pre = vault.previewSpend(owner, key, payee, amt, 0, 0);
        (, F.Reason act) = _try(amt, rid);
        assertEq(uint256(pre), uint256(act), "preview != outcome");
    }

    function test_Preview_MatchesOutcomeAcrossStates() public {
        _setPolicy(_p(100e6, 300e6, 250e6, 300, 4, 0, 0, 0, 0));
        _assertPreviewMatches(100e6, _rid(1)); // ok
        _assertPreviewMatches(101e6, _rid(2)); // OVER_PER_TX
        _assertPreviewMatches(100e6, _rid(3)); // ok (200)
        _assertPreviewMatches(100e6, _rid(4)); // VELOCITY_CAP (300 > 250) / DAILY (300 ok) -> velocity
        _assertPreviewMatches(50e6, _rid(5)); // ok (250 total)
        _assertPreviewMatches(1e6, _rid(6)); // VELOCITY_CAP
        skip(10 minutes);
        _assertPreviewMatches(60e6, _rid(7)); // DAILY_CAP (250+60 > 300)
        _assertPreviewMatches(50e6, _rid(8)); // ok (300)
        _assertPreviewMatches(1e6, _rid(9)); // DAILY_CAP
    }

    function test_Preview_MatchesTxLimitBalanceAndLifecycle() public {
        _setPolicy(_p(100e6, 5_000e6, 5_000e6, 300, 2, 0, 0, 0, 0));
        _assertPreviewMatches(1e6, _rid(1));
        _assertPreviewMatches(1e6, _rid(2));
        _assertPreviewMatches(1e6, _rid(3)); // VELOCITY_TX_LIMIT
        skip(10 minutes);
        // insufficient balance
        vm.prank(owner);
        vault.withdraw(DEPOSIT - 2e6 - 5e6, owner);
        _assertPreviewMatches(6e6, _rid(4)); // INSUFFICIENT_BALANCE
        _assertPreviewMatches(5e6, _rid(5)); // ok
        // freeze
        vm.prank(owner);
        vault.freeze(owner);
        _assertPreviewMatches(1e6, _rid(6)); // FROZEN
        vm.prank(owner);
        vault.unfreeze();
        // revoke
        vm.prank(owner);
        vault.revokeSession(owner, key);
        _assertPreviewMatches(1e6, _rid(7)); // REVOKED
    }

    function test_Preview_MatchesPayeeExpiryAndUnknownKey() public {
        address nobody = makeAddr("nobody");
        F.Reason pre = vault.previewSpend(owner, key, nobody, 1e6, 0, 0);
        (, F.Reason act) = _try(key, nobody, 1e6, _rid(1), bytes32(0), _deadline());
        assertEq(uint256(pre), uint256(F.Reason.PAYEE_NOT_ALLOWED));
        assertEq(uint256(act), uint256(pre));

        pre = vault.previewSpend(owner, key2, payee, 1e6, 0, 0);
        (, act) = _try(key2, payee, 1e6, _rid(2), bytes32(0), _deadline());
        assertEq(uint256(pre), uint256(F.Reason.NO_SESSION));
        assertEq(uint256(act), uint256(pre));

        (F.Policy memory p,,,) = vault.getSession(owner, key);
        vm.warp(p.expiry);
        pre = vault.previewSpend(owner, key, payee, 1e6, 0, 0);
        (, act) = _try(1e6, _rid(3));
        assertEq(uint256(pre), uint256(F.Reason.KEY_EXPIRED));
        assertEq(uint256(act), uint256(pre));
    }

    function test_Preview_MatchesSandboxCap() public {
        _mode(2, 50e6, 0);
        F.Reason pre = vault.previewSpend(owner, key, stranger, 40e6, 0, 0);
        assertEq(uint256(pre), uint256(F.Reason.NONE));
        (bool ok,) = _toStranger(40e6, _rid(1));
        assertTrue(ok);
        pre = vault.previewSpend(owner, key, stranger, 11e6, 0, 0);
        (, F.Reason act) = _toStranger(11e6, _rid(2));
        assertEq(uint256(pre), uint256(F.Reason.SANDBOX_CAP));
        assertEq(uint256(act), uint256(pre));
    }

    function test_Preview_PendingUsageIsAccountedFor() public view {
        // 4_950e6 already pending against a 5_000e6 daily cap
        assertEq(
            uint256(vault.previewSpend(owner, key, payee, 100e6, 4_950e6, 0)), uint256(F.Reason.DAILY_CAP)
        );
        assertEq(uint256(vault.previewSpend(owner, key, payee, 50e6, 4_950e6, 0)), uint256(F.Reason.NONE));
        assertEq(
            uint256(vault.previewSpend(owner, key, payee, 1e6, 0, 1000)), uint256(F.Reason.VELOCITY_TX_LIMIT)
        );
        assertEq(uint256(vault.previewSpend(owner, key, payee, 0, 0, 0)), uint256(F.Reason.BAD_AMOUNT));
    }

    function test_Preview_HugeInputsDoNotOverflowOrRevert() public view {
        uint256 m = type(uint256).max;
        assertEq(uint256(vault.previewSpend(owner, key, payee, m, 0, 0)), uint256(F.Reason.OVER_PER_TX));
        assertEq(uint256(vault.previewSpend(owner, key, payee, 1e6, m, 0)), uint256(F.Reason.DAILY_CAP));
        assertEq(uint256(vault.previewSpend(owner, key, payee, 1e6, 0, m)), uint256(F.Reason.VELOCITY_TX_LIMIT));
        assertEq(uint256(vault.previewSpend(owner, key, payee, m, m, m)), uint256(F.Reason.OVER_PER_TX));
    }
}
