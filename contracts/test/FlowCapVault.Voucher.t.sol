// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {FlowCapVault as F} from "../FlowCapVault.sol";
import {FlowCapVaultTestBase} from "./FlowCapVault.Base.t.sol";

/// @dev settleVouchers batches, signature domain binding, fees.
contract FlowCapVaultVoucherTest is FlowCapVaultTestBase {
    // ----------------------------------------------------------- mixed batch
    function test_Batch_MixedOutcomes() public {
        address blockedPayee = makeAddr("blockedPayee");
        vm.prank(owner);
        vault.setPayeeAllowed(blockedPayee, true);
        usdc.setBlocked(blockedPayee, true);

        F.Voucher[] memory vs = new F.Voucher[](9);
        bytes[] memory sigs = new bytes[](9);
        vs[0] = _v(key, payee, 10e6, _rid(0), bytes32(0));
        sigs[0] = _sign(keyPk, vs[0]);
        vs[1] = _v(key, payee, 1_001e6, _rid(1), bytes32(0));
        sigs[1] = _sign(keyPk, vs[1]);
        vs[2] = _v(key, payee, 10e6, _rid(2), bytes32(0));
        sigs[2] = _sign(badPk, vs[2]);
        vs[3] = _v(key, blockedPayee, 10e6, _rid(3), bytes32(0));
        sigs[3] = _sign(keyPk, vs[3]);
        vs[4] = _v(key, payee, 20e6, _rid(4), bytes32(0));
        sigs[4] = _sign(keyPk, vs[4]);
        vs[5] = vs[0];
        sigs[5] = sigs[0];
        vs[6] = _v(key, payee, 10e6, _rid(6), bytes32(0));
        sigs[6] = hex"deadbeef";
        vs[7] = _v(key, attacker, 10e6, _rid(7), bytes32(0));
        sigs[7] = _sign(keyPk, vs[7]);
        vs[8] = _v(key, payee, 5e6, _rid(8), bytes32(0));
        sigs[8] = _sign(keyPk, vs[8]);

        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 10e6, 0, _rid(0), bytes32(0), true, false);
        _expectRejected(_rid(1), F.Reason.OVER_PER_TX);
        _expectRejected(_rid(2), F.Reason.BAD_SIGNATURE);
        _expectRejected(_rid(3), F.Reason.TRANSFER_FAILED);
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 20e6, 0, _rid(4), bytes32(0), true, false);
        _expectRejected(_rid(0), F.Reason.REPLAY);
        _expectRejected(_rid(6), F.Reason.BAD_SIGNATURE);
        _expectRejected(_rid(7), F.Reason.PAYEE_NOT_ALLOWED);
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 5e6, 0, _rid(8), bytes32(0), true, false);
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);

        assertEq(usdc.balanceOf(payee), 35e6);
        assertEq(usdc.balanceOf(blockedPayee), 0);
        assertEq(vault.balanceOf(owner), DEPOSIT - 35e6);
        assertEq(usdc.balanceOf(address(vault)), DEPOSIT - 35e6);
        // rolled-back / rejected vouchers did not consume their requestId
        assertFalse(vault.usedRequest(owner, key, _rid(3)), "failed transfer rolled back");
        assertFalse(vault.usedRequest(owner, key, _rid(1)));
        assertTrue(vault.usedRequest(owner, key, _rid(4)));
        (uint256 daily,,,, uint256 total,,,) = vault.usageOf(owner, key);
        assertEq(daily, 35e6);
        assertEq(total, 35e6);
    }

    function test_Batch_BlocklistedPayeeVoucherThenRecoversWhenUnblocked() public {
        usdc.setBlocked(payee, true);
        F.Voucher memory vo = _v(key, payee, 10e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        _expectRejected(_rid(1), F.Reason.TRANSFER_FAILED);
        _settleOne(vo, sig);
        assertEq(vault.balanceOf(owner), DEPOSIT);
        usdc.setBlocked(payee, false);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(payee), 10e6);
    }

    function test_DirectSpend_ToBlocklistedPayeeRevertsAtomically() public {
        usdc.setBlocked(payee, true);
        vm.prank(key);
        vm.expectRevert();
        vault.spend(owner, payee, 10e6, _rid(1), bytes32(0), _deadline());
        assertEq(vault.balanceOf(owner), DEPOSIT);
        assertFalse(vault.usedRequest(owner, key, _rid(1)));
        (uint256 daily,,,, uint256 total,,,) = vault.usageOf(owner, key);
        assertEq(daily, 0);
        assertEq(total, 0);
    }

    function test_Batch_LengthMismatchAndTooLarge() public {
        F.Voucher[] memory vs = new F.Voucher[](2);
        bytes[] memory sigs = new bytes[](1);
        vm.expectRevert(F.LengthMismatch.selector);
        vault.settleVouchers(vs, sigs);

        vs = new F.Voucher[](51);
        sigs = new bytes[](51);
        vm.expectRevert(F.BatchTooLarge.selector);
        vault.settleVouchers(vs, sigs);

        vs = new F.Voucher[](0);
        sigs = new bytes[](0);
        vault.settleVouchers(vs, sigs); // empty batch is a no-op
    }

    function test_Batch_MicroVoucherBelowDirectMinIsAllowed() public {
        F.Voucher memory vo = _v(key, payee, 1, _rid(1), bytes32(0));
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 1);
    }

    function test_Batch_ZeroAmountAndUnknownSessionRejected() public {
        F.Voucher memory zero = _v(key, payee, 0, _rid(1), bytes32(0));
        _expectRejected(_rid(1), F.Reason.BAD_AMOUNT);
        _settleOne(zero, _sign(keyPk, zero));

        F.Voucher memory unknown = _v(key2, payee, 1e6, _rid(2), bytes32(0));
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SpendRejected(owner, key2, _rid(2), uint8(F.Reason.NO_SESSION));
        _settleOne(unknown, _sign(key2Pk, unknown));
        assertEq(usdc.balanceOf(payee), 0);
    }

    function test_ExecuteVoucher_OnlyCallableBySelf() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        vm.prank(attacker);
        vm.expectRevert(F.Unauthorized.selector);
        vault.executeVoucher(vo);
        vm.prank(key);
        vm.expectRevert(F.Unauthorized.selector);
        vault.executeVoucher(vo);
    }

    // ----------------------------------------------------- domain / signatures
    function _assertBadSig(F.Voucher memory vo, bytes memory sig) internal {
        _expectRejected(vo.requestId, F.Reason.BAD_SIGNATURE);
        _settleOne(vo, sig);
        assertEq(usdc.balanceOf(vo.payee), 0, "must not pay");
        assertFalse(vault.usedRequest(vo.owner, vo.sessionKey, vo.requestId));
    }

    function test_Domain_VoucherForAnotherChainRejected() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _signWithDomain(keyPk, vo, _domain(block.chainid + 1, address(vault)));
        _assertBadSig(vo, sig);
    }

    function test_Domain_VoucherForAnotherContractRejected() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _signWithDomain(keyPk, vo, _domain(block.chainid, makeAddr("otherVault")));
        _assertBadSig(vo, sig);
    }

    function test_Domain_VoucherSignedForSecondVaultInstanceRejected() public {
        F second = new F(usdc, feeAdmin, MIN_DIRECT);
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _signWithDomain(keyPk, vo, second.domainSeparator());
        _assertBadSig(vo, sig);
    }

    function test_Domain_ChainIdForkInvalidatesOldSignatures() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);
        vm.chainId(block.chainid + 1000);
        _assertBadSig(vo, sig);
    }

    function test_Domain_SanityCorrectDomainAccepted() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        _settleOne(vo, _signWithDomain(keyPk, vo, _domain(block.chainid, address(vault))));
        assertEq(usdc.balanceOf(payee), 1e6);
    }

    function test_Signature_TamperedFieldsRejected() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        bytes memory sig = _sign(keyPk, vo);

        F.Voucher memory t = _v(key, payee, 2e6, _rid(1), bytes32(0)); // amount
        _assertBadSig(t, sig);
        t = _v(key, attacker, 1e6, _rid(1), bytes32(0)); // payee
        _assertBadSig(t, sig);
        t = _v(key, payee, 1e6, _rid(1), keccak256("x")); // payloadHash
        _assertBadSig(t, sig);
        t = _v(key, payee, 1e6, _rid(1), bytes32(0));
        t.deadline += 1;
        _assertBadSig(t, sig);
    }

    function test_Signature_SignerMustBeTheSessionKey() public {
        // badSigner signs a voucher that names `key` as sessionKey
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        _assertBadSig(vo, _sign(badPk, vo));
        // a key signing for a different owner's namespace does not pay out of `owner`
        F.Voucher memory vo2 = _v(key2, payee, 1e6, _rid(2), bytes32(0));
        vo2.sessionKey = key;
        _assertBadSig(vo2, _sign(key2Pk, vo2));
    }

    function test_Signature_EmptyAndMalformedRejected() public {
        F.Voucher memory vo = _v(key, payee, 1e6, _rid(1), bytes32(0));
        _assertBadSig(vo, "");
        _assertBadSig(vo, new bytes(65)); // all-zero signature
        _assertBadSig(vo, new bytes(64));
    }

    // -------------------------------------------------------------------- fees
    function test_Fee_DirectSpendSplitsAmountAndFee() public {
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient); // 0.5%
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 200e6, 1e6, _rid(1), bytes32(0), false, false);
        _spend(200e6, _rid(1));
        assertEq(usdc.balanceOf(payee), 199e6);
        assertEq(usdc.balanceOf(feeRecipient), 1e6);
        assertEq(vault.balanceOf(owner), DEPOSIT - 200e6, "owner is debited the gross amount");
        assertEq(usdc.balanceOf(address(vault)), DEPOSIT - 200e6);
    }

    function test_Fee_VoucherSpendSplitsAmountAndFee() public {
        vm.prank(feeAdmin);
        vault.setFee(25, feeRecipient); // 0.25%
        F.Voucher memory vo = _v(key, payee, 400e6, _rid(1), bytes32(0));
        vm.expectEmit(true, true, true, true, address(vault));
        emit F.Spent(owner, key, payee, 400e6, 1e6, _rid(1), bytes32(0), true, false);
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 399e6);
        assertEq(usdc.balanceOf(feeRecipient), 1e6);
    }

    function test_Fee_RoundsDownAndSkipsZeroFeeTransfer() public {
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient);
        F.Voucher memory vo = _v(key, payee, 99, _rid(1), bytes32(0)); // 99*100/10000 = 0
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 99);
        assertEq(usdc.balanceOf(feeRecipient), 0);
    }

    function test_Fee_ZeroBpsMeansNoFee() public {
        vm.startPrank(feeAdmin);
        vault.setFee(50, feeRecipient);
        vault.setFee(0, address(0));
        vm.stopPrank();
        _spend(100e6, _rid(1));
        assertEq(usdc.balanceOf(payee), 100e6);
        assertEq(usdc.balanceOf(feeRecipient), 0);
    }

    function test_Fee_BlockedRecipientRollsBackVoucher() public {
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient);
        usdc.setBlocked(feeRecipient, true);
        F.Voucher memory vo = _v(key, payee, 100e6, _rid(1), bytes32(0));
        _expectRejected(_rid(1), F.Reason.TRANSFER_FAILED);
        _settleOne(vo, _sign(keyPk, vo));
        assertEq(usdc.balanceOf(payee), 0, "payee transfer rolled back with the fee transfer");
        assertEq(vault.balanceOf(owner), DEPOSIT);
    }

    function test_Fee_DisabledPermanentlyWhenFeeAdminZero() public {
        F noFee = new F(usdc, address(0), 0);
        vm.startPrank(owner);
        usdc.approve(address(noFee), type(uint256).max);
        noFee.deposit(1_000e6);
        noFee.setPayeeAllowed(payee, true);
        noFee.createSession(key, _defaultPolicy());
        vm.stopPrank();

        address[3] memory callers = [address(0), owner, attacker];
        for (uint256 i; i < callers.length; ++i) {
            vm.prank(callers[i]);
            vm.expectRevert(F.Unauthorized.selector);
            noFee.setFee(100, feeRecipient);
        }
        vm.prank(key);
        noFee.spend(owner, payee, 100e6, _rid(1), bytes32(0), _deadline());
        assertEq(usdc.balanceOf(payee), 100e6, "no fee taken");
        assertEq(noFee.feeBps(), 0);
    }
}
