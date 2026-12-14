// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {FlowCapVault as F} from "../FlowCapVault.sol";
import {MockERC20} from "../test-helpers/MockERC20.sol";

/// @dev Bounded action surface for the invariant fuzzer.
contract FlowCapHandler is Test {
    F public vault;
    MockERC20 public usdc;
    address public payee;
    address public feeRecipient;
    address public sink;

    uint256 public constant N = 3;
    address[3] public owners;
    address[3] public keys;
    uint256[3] internal keyPks;

    uint256 public ghostDeposited;
    uint256 public ghostWithdrawn;
    uint256 public nonce;

    constructor(F v, MockERC20 t, address payee_, address feeRecipient_, address sink_) {
        vault = v;
        usdc = t;
        payee = payee_;
        feeRecipient = feeRecipient_;
        sink = sink_;
        for (uint256 i; i < N; ++i) {
            owners[i] = makeAddr(string.concat("hOwner", vm.toString(i)));
            (keys[i], keyPks[i]) = makeAddrAndKey(string.concat("hKey", vm.toString(i)));
            usdc.mint(owners[i], 1e15);
            vm.startPrank(owners[i]);
            usdc.approve(address(vault), type(uint256).max);
            vault.setPayeeAllowed(payee_, true);
            vault.createSession(
                keys[i],
                F.Policy({
                    maxPerTx: 1_000e6,
                    dailyCap: 5_000e6,
                    velocityCap: 3_000e6,
                    velocityWindow: 600,
                    velocityMaxTx: 20,
                    repeatLimit: i == 2 ? 3 : 0,
                    mode: 0,
                    sandboxDailyCap: 0,
                    registryMinScore: 0,
                    expiry: uint64(block.timestamp + 365 days)
                })
            );
            vm.stopPrank();
        }
    }

    function _i(uint256 seed) internal pure returns (uint256) {
        return seed % N;
    }

    function deposit(uint256 seed, uint256 amt) external {
        amt = bound(amt, 0, 50_000e6);
        uint256 i = _i(seed);
        vm.prank(owners[i]);
        vault.deposit(amt);
        ghostDeposited += amt;
    }

    function depositFor(uint256 fromSeed, uint256 toSeed, uint256 amt) external {
        amt = bound(amt, 0, 50_000e6);
        vm.prank(owners[_i(fromSeed)]);
        vault.depositFor(owners[_i(toSeed)], amt);
        ghostDeposited += amt;
    }

    function withdraw(uint256 seed, uint256 amt) external {
        uint256 i = _i(seed);
        amt = bound(amt, 0, vault.balanceOf(owners[i]));
        vm.prank(owners[i]);
        vault.withdraw(amt, sink);
        ghostWithdrawn += amt;
    }

    function spend(uint256 seed, uint256 amt, uint256 payloadSeed) external {
        uint256 i = _i(seed);
        amt = bound(amt, 1e4, 1_200e6);
        bytes32 ph = bytes32(payloadSeed % 3);
        vm.prank(keys[i]);
        try vault.spend(owners[i], payee, amt, bytes32(++nonce), ph, uint64(block.timestamp + 600)) {} catch {}
    }

    function settle(uint256 seed, uint256 amt, bool reuseRequestId) external {
        uint256 i = _i(seed);
        amt = bound(amt, 1, 1_200e6);
        F.Voucher memory vo = F.Voucher(
            owners[i], keys[i], payee, amt, bytes32(reuseRequestId ? nonce : ++nonce), uint64(block.timestamp + 600), bytes32(0)
        );
        bytes32 sh = keccak256(
            abi.encode(
                vault.SPEND_TYPEHASH(), vo.owner, vo.sessionKey, vo.payee, vo.amount, vo.requestId, vo.deadline, vo.payloadHash
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", vault.domainSeparator(), sh));
        (uint8 sv, bytes32 sr, bytes32 ss) = vm.sign(keyPks[i], digest);
        F.Voucher[] memory vs = new F.Voucher[](1);
        bytes[] memory sigs = new bytes[](1);
        vs[0] = vo;
        sigs[0] = abi.encodePacked(sr, ss, sv);
        vault.settleVouchers(vs, sigs);
    }

    function warp(uint256 secs) external {
        vm.warp(block.timestamp + bound(secs, 0, 2 hours));
    }

    function freezeToggle(uint256 seed, bool on) external {
        uint256 i = _i(seed);
        vm.startPrank(owners[i]);
        if (on) vault.freeze(owners[i]);
        else vault.unfreeze();
        vm.stopPrank();
    }

    function reinstate(uint256 seed) external {
        uint256 i = _i(seed);
        vm.prank(owners[i]);
        try vault.reinstateSession(keys[i]) {} catch {}
    }

    function blockPayee(bool on) external {
        usdc.setBlocked(payee, on);
    }

    // ------------------------------------------------------------- views
    function sumBalances() public view returns (uint256 s) {
        for (uint256 i; i < N; ++i) {
            s += vault.balanceOf(owners[i]);
        }
    }

    function sumTotalSpent() public view returns (uint256 s) {
        for (uint256 i; i < N; ++i) {
            (,,,, uint256 total,,,) = vault.usageOf(owners[i], keys[i]);
            s += total;
        }
    }
}

contract FlowCapVaultInvariantTest is Test {
    F internal vault;
    MockERC20 internal usdc;
    FlowCapHandler internal handler;
    address internal payee = makeAddr("payee");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal feeAdmin = makeAddr("feeAdmin");
    address internal sink = makeAddr("sink");

    function setUp() public {
        vm.warp(1_700_006_400);
        usdc = new MockERC20("Mock USDC", "mUSDC", 6);
        vault = new F(usdc, feeAdmin, 1e4);
        vm.prank(feeAdmin);
        vault.setFee(50, feeRecipient); // exercise fee accounting too
        handler = new FlowCapHandler(vault, usdc, payee, feeRecipient, sink);
        targetContract(address(handler));
    }

    function _paidOut() internal view returns (uint256) {
        return usdc.balanceOf(payee) + usdc.balanceOf(feeRecipient);
    }

    /// owner balances + everything paid out to payees/fees never exceeds deposits
    function invariant_BalancesPlusPaidOutNeverExceedDeposits() public view {
        assertLe(handler.sumBalances() + _paidOut(), handler.ghostDeposited());
    }

    /// exact conservation: deposits = withdrawn + balances + paid out
    function invariant_ExactConservation() public view {
        assertEq(handler.ghostDeposited(), handler.ghostWithdrawn() + handler.sumBalances() + _paidOut());
    }

    /// the vault always holds exactly the sum of owner balances (fully backed)
    function invariant_VaultTokenBalanceBacksOwnerBalances() public view {
        assertEq(usdc.balanceOf(address(vault)), handler.sumBalances());
    }

    /// recorded totalSpent equals what left the vault to payees + fee recipient
    function invariant_TotalSpentMatchesPayouts() public view {
        assertEq(handler.sumTotalSpent(), _paidOut());
    }

    /// no key ever has more than its daily cap inside the sliding window
    function invariant_DailyUsageNeverAboveCap() public view {
        for (uint256 i; i < handler.N(); ++i) {
            (uint256 daily, uint256 vel,,,,,,) = vault.usageOf(handler.owners(i), handler.keys(i));
            assertLe(daily, 5_000e6);
            assertLe(vel, 3_000e6);
        }
    }
}
