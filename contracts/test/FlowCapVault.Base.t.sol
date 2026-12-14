// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {FlowCapVault as F} from "../FlowCapVault.sol";
import {MockERC20} from "../test-helpers/MockERC20.sol";

/// @dev Shared fixtures. No test functions here (every category inherits this).
abstract contract FlowCapVaultTestBase is Test {
    F internal vault;
    MockERC20 internal usdc;

    address internal owner = makeAddr("owner");
    address internal guardian = makeAddr("guardian");
    address internal feeAdmin = makeAddr("feeAdmin");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal payee = makeAddr("payee");
    address internal attacker = makeAddr("attacker");
    address internal key;
    uint256 internal keyPk;
    address internal key2;
    uint256 internal key2Pk;
    address internal badSigner;
    uint256 internal badPk;

    // 2023-11-23 00:00:00 UTC (multiple of 86400)
    uint256 internal constant MIDNIGHT = 19676 * 86400;
    uint256 internal constant DEPOSIT = 100_000e6;
    uint256 internal constant MIN_DIRECT = 1e4;

    function setUp() public virtual {
        vm.warp(MIDNIGHT + 12 hours);
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        vault = new F(usdc, feeAdmin, MIN_DIRECT);
        (key, keyPk) = makeAddrAndKey("key");
        (key2, key2Pk) = makeAddrAndKey("key2");
        (badSigner, badPk) = makeAddrAndKey("badSigner");

        usdc.mint(owner, DEPOSIT * 10);
        vm.startPrank(owner);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(DEPOSIT);
        vault.setPayeeAllowed(payee, true);
        vault.createSession(key, _defaultPolicy());
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- policies
    function _defaultPolicy() internal view returns (F.Policy memory) {
        return _p(1_000e6, 5_000e6, 5_000e6, 300, 1000, 0, 0, 0, 0);
    }

    function _p(
        uint128 maxPerTx,
        uint128 dailyCap,
        uint128 velCap,
        uint32 velWin,
        uint16 velMaxTx,
        uint8 repeatLimit,
        uint8 mode,
        uint128 sandboxCap,
        uint256 minScore
    ) internal view returns (F.Policy memory) {
        return F.Policy({
            maxPerTx: maxPerTx,
            dailyCap: dailyCap,
            velocityCap: velCap,
            velocityWindow: velWin,
            velocityMaxTx: velMaxTx,
            repeatLimit: repeatLimit,
            mode: mode,
            sandboxDailyCap: sandboxCap,
            registryMinScore: minScore,
            expiry: uint64(block.timestamp + 30 days)
        });
    }

    /// @dev Owner swaps the policy of `key` (usage history is retained by the vault).
    function _setPolicy(F.Policy memory p) internal {
        vm.prank(owner);
        vault.updatePolicy(key, p);
    }

    // ----------------------------------------------------------- direct spends
    function _rid(uint256 i) internal pure returns (bytes32) {
        return bytes32(i + 1);
    }

    function _deadline() internal view returns (uint64) {
        return uint64(block.timestamp + 600);
    }

    /// @dev Direct spend by `key` to `payee`; expected to succeed.
    function _spend(uint256 amt, bytes32 rid) internal {
        vm.prank(key);
        vault.spend(owner, payee, amt, rid, bytes32(0), _deadline());
    }

    /// @dev Direct spend that must revert with SpendDenied(reason).
    function _spendDenied(uint256 amt, bytes32 rid, F.Reason reason) internal {
        uint64 dl = _deadline();
        vm.expectRevert(abi.encodeWithSelector(F.SpendDenied.selector, reason));
        vm.prank(key);
        vault.spend(owner, payee, amt, rid, bytes32(0), dl);
    }

    /// @dev Low-level direct spend. Returns (success, denial reason). Reverts the TEST on non-SpendDenied errors.
    function _try(address k, address p, uint256 amt, bytes32 rid, bytes32 ph, uint64 dl)
        internal
        returns (bool ok, F.Reason r)
    {
        vm.prank(k);
        (bool s, bytes memory ret) =
            address(vault).call(abi.encodeCall(vault.spend, (owner, p, amt, rid, ph, dl)));
        if (s) return (true, F.Reason.NONE);
        require(ret.length == 36 && bytes4(ret) == F.SpendDenied.selector, "unexpected revert");
        uint256 v;
        assembly {
            v := mload(add(ret, 36))
        }
        return (false, F.Reason(v));
    }

    function _try(uint256 amt, bytes32 rid) internal returns (bool, F.Reason) {
        return _try(key, payee, amt, rid, bytes32(0), _deadline());
    }

    // ---------------------------------------------------------------- vouchers
    function _v(address k, address p, uint256 amt, bytes32 rid, bytes32 ph)
        internal
        view
        returns (F.Voucher memory)
    {
        return F.Voucher(owner, k, p, amt, rid, _deadline(), ph);
    }

    function _digestFor(F.Voucher memory vo, bytes32 dom) internal view returns (bytes32) {
        bytes32 sh = keccak256(
            abi.encode(
                vault.SPEND_TYPEHASH(), vo.owner, vo.sessionKey, vo.payee, vo.amount, vo.requestId, vo.deadline, vo.payloadHash
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", dom, sh));
    }

    function _signWithDomain(uint256 pk, F.Voucher memory vo, bytes32 dom) internal view returns (bytes memory) {
        (uint8 sv, bytes32 sr, bytes32 ss) = vm.sign(pk, _digestFor(vo, dom));
        return abi.encodePacked(sr, ss, sv);
    }

    function _sign(uint256 pk, F.Voucher memory vo) internal view returns (bytes memory) {
        return _signWithDomain(pk, vo, vault.domainSeparator());
    }

    function _domain(uint256 chainId, address verifying) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("FlowCapVault")),
                keccak256(bytes("1")),
                chainId,
                verifying
            )
        );
    }

    /// @dev Relays a single voucher via a third party (anyone may relay).
    function _settleOne(F.Voucher memory vo, bytes memory sig) internal {
        F.Voucher[] memory vs = new F.Voucher[](1);
        bytes[] memory sigs = new bytes[](1);
        vs[0] = vo;
        sigs[0] = sig;
        vm.prank(attacker);
        vault.settleVouchers(vs, sigs);
    }

    function _expectRejected(bytes32 rid, F.Reason r) internal {
        vm.expectEmit(true, true, false, true, address(vault));
        emit F.SpendRejected(owner, key, rid, uint8(r));
    }
}
