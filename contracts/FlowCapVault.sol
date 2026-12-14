// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IPayeeRegistry} from "./interfaces/IPayeeRegistry.sol";
import {SlidingWindow} from "./libraries/SlidingWindow.sol";

/// @notice Multi-tenant USDC spending vault with revocable agent session keys.
/// @dev Amounts use the supplied token's base units (Arc USDC has 6 decimals).
/// No session-key execution, arbitrary approvals, or owner withdrawal delegation.
contract FlowCapVault is EIP712, ReentrancyGuard {
    using SafeERC20 for IERC20;
    using SlidingWindow for SlidingWindow.Window;

    enum Reason {
        NONE, BAD_AMOUNT, DEADLINE, NO_SESSION, REVOKED, TRIPPED, FROZEN,
        KEY_EXPIRED, REPLAY, OVER_PER_TX, PAYEE_NOT_ALLOWED, SANDBOX_CAP,
        DAILY_CAP, VELOCITY_CAP, VELOCITY_TX_LIMIT, INSUFFICIENT_BALANCE,
        BAD_SIGNATURE, TRANSFER_FAILED, BREAKER_TRIPPED, BELOW_DIRECT_MIN,
        PAYLOAD_REQUIRED
    }

    struct Policy {
        uint128 maxPerTx;
        uint128 dailyCap;
        uint128 velocityCap;
        uint32 velocityWindow;
        uint16 velocityMaxTx;
        uint8 repeatLimit;
        uint8 mode;
        uint128 sandboxDailyCap;
        uint256 registryMinScore;
        uint64 expiry;
    }

    /// @dev Counts the current and previous aligned hour buckets, conservatively
    /// covering every rolling hour while retaining up to two hours of repeats.
    struct BreakerWindow {
        uint64 bucket;
        uint32 cur;
        uint32 prev;
    }

    struct Session {
        Policy policy;
        bool exists;
        bool revoked;
        bool tripped;
        uint256 totalSpent;
        uint32 breakerEpoch;
        mapping(uint32 => mapping(bytes32 => BreakerWindow)) repeats;
        SlidingWindow.Window daily;
        SlidingWindow.Window velocity;
        SlidingWindow.Window velocityTx;
        SlidingWindow.Window sandbox;
    }

    struct Voucher {
        address owner;
        address sessionKey;
        address payee;
        uint256 amount;
        bytes32 requestId;
        uint64 deadline;
        bytes32 payloadHash;
    }

    bytes32 public constant SPEND_TYPEHASH = keccak256(
        "Spend(address owner,address sessionKey,address payee,uint256 amount,bytes32 requestId,uint64 deadline,bytes32 payloadHash)"
    );
    IERC20 public immutable usdc;
    address public immutable feeAdmin;
    uint256 public immutable minDirectSpend;
    uint16 public feeBps;
    address public feeRecipient;

    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => Session)) private _sessions;
    mapping(address => mapping(address => mapping(bytes32 => bool))) public usedRequest;
    mapping(address => address) public guardian;
    mapping(address => bool) public frozen;
    mapping(address => mapping(address => bool)) public payeeAllowed;
    mapping(address => address) public registry;

    error Unauthorized();
    error InvalidAddress();
    error InvalidPolicy();
    error KeyAlreadyUsed();
    error SessionNotLive();
    error InvalidFee();
    error InsufficientBalance();
    error SpendDenied(Reason reason);
    error LengthMismatch();
    error BatchTooLarge();

    event Deposited(address indexed owner, address indexed from, uint256 amount);
    event Withdrawn(address indexed owner, address indexed to, uint256 amount);
    event SessionCreated(address indexed owner, address indexed key, Policy policy);
    event SessionUpdated(address indexed owner, address indexed key, Policy policy);
    event SessionRevoked(address indexed owner, address indexed key, address by);
    event SessionReinstated(address indexed owner, address indexed key);
    event Frozen(address indexed owner, address by);
    event Unfrozen(address indexed owner);
    event GuardianSet(address indexed owner, address guardian);
    event PayeeAllowed(address indexed owner, address indexed payee, bool allowed);
    event RegistrySet(address indexed owner, address registry);
    event Spent(
        address indexed owner, address indexed key, address indexed payee,
        uint256 amount, uint256 fee, bytes32 requestId, bytes32 payloadHash,
        bool viaVoucher, bool sandboxed
    );
    event SpendRejected(address indexed owner, address indexed key, bytes32 requestId, uint8 reason);
    event CircuitBreakerTripped(address indexed owner, address indexed key, address payee, bytes32 payloadHash);
    event FeeSet(uint16 bps, address recipient);

    /// @notice Initializes the token, immutable fee administrator and direct-spend floor.
    /// @dev Supply Arc USDC (0x3600000000000000000000000000000000000000) on Arc.
    /// A zero fee administrator permanently disables fees.
    constructor(IERC20 usdc_, address feeAdmin_, uint256 minDirectSpend_)
        EIP712("FlowCapVault", "1")
    {
        if (address(usdc_) == address(0)) revert InvalidAddress();
        usdc = usdc_;
        feeAdmin = feeAdmin_;
        minDirectSpend = minDirectSpend_;
    }

    modifier onlySelf() {
        if (msg.sender != address(this)) revert Unauthorized();
        _;
    }

    /// @notice Sets a fee of at most 0.5%; zero disables it; only the immutable fee administrator may call.
    function setFee(uint16 bps, address recipient) external {
        if (msg.sender != feeAdmin || feeAdmin == address(0)) revert Unauthorized();
        if (bps > 50 || (bps != 0 && recipient == address(0))) revert InvalidFee();
        feeBps = bps;
        feeRecipient = recipient;
        emit FeeSet(bps, recipient);
    }

    /// @notice Pulls USDC from the caller and credits the caller's owner balance.
    function deposit(uint256 amount) external nonReentrant {
        _deposit(msg.sender, amount);
    }

    /// @notice Pulls USDC from the caller and credits a specified owner's balance.
    function depositFor(address owner, uint256 amount) external nonReentrant {
        if (owner == address(0)) revert InvalidAddress();
        _deposit(owner, amount);
    }

    function _deposit(address owner, uint256 amount) private {
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        _balances[owner] += amount;
        emit Deposited(owner, msg.sender, amount);
    }

    /// @notice Withdraws only the caller's balance, including while frozen.
    /// @dev Direct on-chain CLI/emergency exit; no session key or guardian authority.
    function withdraw(uint256 amount, address to) external nonReentrant {
        if (to == address(0)) revert InvalidAddress();
        if (amount > _balances[msg.sender]) revert InsufficientBalance();
        _balances[msg.sender] -= amount;
        usdc.safeTransfer(to, amount);
        emit Withdrawn(msg.sender, to, amount);
    }

    /// @notice Returns an owner's deposited, unspent token balance.
    function balanceOf(address owner) external view returns (uint256) {
        return _balances[owner];
    }

    /// @notice Sets or removes the caller's guardian; direct on-chain CLI/emergency path.
    function setGuardian(address nextGuardian) external {
        guardian[msg.sender] = nextGuardian;
        emit GuardianSet(msg.sender, nextGuardian);
    }

    /// @notice Freezes all owner sessions; direct on-chain CLI/emergency path for owner or guardian.
    function freeze(address owner) external {
        _requireOwnerOrGuardian(owner);
        frozen[owner] = true;
        emit Frozen(owner, msg.sender);
    }

    /// @notice Unfreezes the caller's sessions; owner-only on-chain CLI/emergency path.
    function unfreeze() external {
        frozen[msg.sender] = false;
        emit Unfrozen(msg.sender);
    }

    /// @notice Permanently revokes a key; direct on-chain CLI/emergency path for owner or guardian.
    function revokeSession(address owner, address key) external {
        _requireOwnerOrGuardian(owner);
        Session storage s = _sessions[owner][key];
        if (!s.exists) revert SessionNotLive();
        s.revoked = true;
        emit SessionRevoked(owner, key, msg.sender);
    }

    function _requireOwnerOrGuardian(address owner) private view {
        address ownerGuardian = guardian[owner];
        if (msg.sender != owner && (ownerGuardian == address(0) || msg.sender != ownerGuardian)) {
            revert Unauthorized();
        }
    }

    /// @notice Updates the caller's owner-level payee whitelist.
    function setPayeeAllowed(address payee, bool allowed) external {
        payeeAllowed[msg.sender][payee] = allowed;
        emit PayeeAllowed(msg.sender, payee, allowed);
    }

    /// @notice Selects an IPayeeRegistry (including a Kyro-style adapter), or zero to disable.
    function setRegistry(address nextRegistry) external {
        registry[msg.sender] = nextRegistry;
        emit RegistrySet(msg.sender, nextRegistry);
    }

    /// @notice Creates a never-before-used session key for the caller's balance.
    function createSession(address key, Policy calldata p) external {
        if (key == address(0) || key == msg.sender) revert InvalidAddress();
        Session storage s = _sessions[msg.sender][key];
        if (s.exists) revert KeyAlreadyUsed();
        _validatePolicy(p);
        s.exists = true;
        s.policy = p;
        emit SessionCreated(msg.sender, key, p);
    }

    /// @notice Updates a non-revoked, unexpired session without clearing any usage history.
    /// @dev Velocity rings retain the full 61-minute capacity even under shorter policies.
    function updatePolicy(address key, Policy calldata p) external {
        Session storage s = _sessions[msg.sender][key];
        _requireLive(s);
        _validatePolicy(p);
        s.policy = p;
        emit SessionUpdated(msg.sender, key, p);
    }

    /// @notice Clears only the breaker and repeat tracking; never revives revoked keys.
    function reinstateSession(address key) external {
        Session storage s = _sessions[msg.sender][key];
        _requireLive(s);
        s.tripped = false;
        s.breakerEpoch += 1;
        emit SessionReinstated(msg.sender, key);
    }

    function _requireLive(Session storage s) private view {
        if (!s.exists || s.revoked || block.timestamp >= s.policy.expiry) revert SessionNotLive();
    }

    function _validatePolicy(Policy calldata p) private view {
        if (
            p.maxPerTx == 0 || p.maxPerTx > p.dailyCap || p.velocityCap == 0
                || p.velocityCap > p.dailyCap || p.velocityWindow < 60
                || p.velocityWindow > 3600 || p.velocityWindow % 60 != 0
                || p.velocityMaxTx == 0 || p.mode > 2 || p.sandboxDailyCap > p.dailyCap
                || p.expiry <= block.timestamp
        ) revert InvalidPolicy();
    }

    /// @notice Spends as the calling session key, subject to the direct-spend floor.
    /// @dev A newly tripped breaker persists and returns normally; other denials revert.
    /// When repeatLimit is nonzero, direct spends and vouchers require a nonzero
    /// payloadHash. Repeats count the current and previous aligned hour buckets,
    /// covering any rolling hour conservatively (up to two hours of history).
    function spend(
        address owner, address payee, uint256 amount, bytes32 requestId,
        bytes32 payloadHash, uint64 deadline
    ) external nonReentrant {
        if (amount < minDirectSpend) revert SpendDenied(Reason.BELOW_DIRECT_MIN);
        (bool ok, Reason reason) = _trySpend(owner, msg.sender, payee, amount, requestId, payloadHash, deadline);
        if (!ok && reason != Reason.BREAKER_TRIPPED) revert SpendDenied(reason);
    }

    /// @notice Relays up to 50 independently signed vouchers, including micropayments.
    /// @dev Token-transfer reverts roll back only their self-call, not the whole batch.
    function settleVouchers(Voucher[] calldata vouchers, bytes[] calldata sigs) external nonReentrant {
        if (vouchers.length != sigs.length) revert LengthMismatch();
        if (vouchers.length > 50) revert BatchTooLarge();
        for (uint256 i; i < vouchers.length; ++i) {
            Voucher calldata v = vouchers[i];
            bytes32 digest = _hashTypedDataV4(keccak256(abi.encode(
                SPEND_TYPEHASH, v.owner, v.sessionKey, v.payee, v.amount,
                v.requestId, v.deadline, v.payloadHash
            )));
            (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, sigs[i]);
            if (err != ECDSA.RecoverError.NoError || signer != v.sessionKey || signer == address(0)) {
                emit SpendRejected(v.owner, v.sessionKey, v.requestId, uint8(Reason.BAD_SIGNATURE));
                continue;
            }
            try this.executeVoucher(v) returns (bool ok, Reason reason) {
                if (!ok) emit SpendRejected(v.owner, v.sessionKey, v.requestId, uint8(reason));
            } catch {
                emit SpendRejected(v.owner, v.sessionKey, v.requestId, uint8(Reason.TRANSFER_FAILED));
            }
        }
    }

    /// @notice Isolated execution boundary callable only by this contract during settlement.
    /// @dev Deliberately not nonReentrant: the enclosing settlement holds the guard.
    function executeVoucher(Voucher calldata v) external onlySelf returns (bool ok, Reason reason) {
        return _trySpend(v.owner, v.sessionKey, v.payee, v.amount, v.requestId, v.payloadHash, v.deadline);
    }

    function _trySpend(
        address owner, address key, address payee, uint256 amount,
        bytes32 requestId, bytes32 payloadHash, uint64 deadline
    ) internal returns (bool ok, Reason reason) {
        if (amount == 0) return (false, Reason.BAD_AMOUNT);
        if (block.timestamp > deadline || uint256(deadline) - block.timestamp > 1 hours) {
            return (false, Reason.DEADLINE);
        }
        Session storage s = _sessions[owner][key];
        reason = _sessionReason(owner, s);
        if (reason != Reason.NONE) return (false, reason);
        if (s.policy.repeatLimit > 0 && payloadHash == bytes32(0)) {
            return (false, Reason.PAYLOAD_REQUIRED);
        }
        if (usedRequest[owner][key][requestId]) return (false, Reason.REPLAY);
        bool sandboxed;
        (reason, sandboxed) = _usageReason(owner, payee, s, amount, 0, 0);
        if (reason != Reason.NONE) return (false, reason);

        if (payloadHash != bytes32(0)) {
            BreakerWindow storage repeats = s.repeats[s.breakerEpoch][payloadHash];
            uint64 bucket = uint64(block.timestamp / 1 hours);
            if (bucket != repeats.bucket) {
                repeats.prev = uint256(bucket) == uint256(repeats.bucket) + 1 ? repeats.cur : 0;
                repeats.cur = 0;
                repeats.bucket = bucket;
            }
            uint256 nextRepeat = uint256(repeats.prev) + repeats.cur + 1;
            if (s.policy.repeatLimit > 0 && nextRepeat > s.policy.repeatLimit) {
                s.tripped = true;
                emit CircuitBreakerTripped(owner, key, payee, payloadHash);
                return (false, Reason.BREAKER_TRIPPED);
            }
            repeats.cur += 1;
        }
        usedRequest[owner][key][requestId] = true;
        s.daily.add(uint128(amount), block.timestamp, 3600, 25);
        // A fixed modulus preserves history when velocityWindow changes. Queries
        // select exactly velocityWindow/60 + 1 buckets from this 61-slot ring.
        s.velocity.add(uint128(amount), block.timestamp, 60, 61);
        s.velocityTx.add(1, block.timestamp, 60, 61);
        if (sandboxed) s.sandbox.add(uint128(amount), block.timestamp, 3600, 25);
        _balances[owner] -= amount;
        s.totalSpent += amount;
        _transferSpend(owner, key, payee, amount, requestId, payloadHash, sandboxed);
        return (true, Reason.NONE);
    }

    function _transferSpend(
        address owner, address key, address payee, uint256 amount,
        bytes32 requestId, bytes32 payloadHash, bool sandboxed
    ) private {
        uint256 fee = amount * feeBps / 10_000;
        address recipient = feeRecipient;
        usdc.safeTransfer(payee, amount - fee);
        if (fee != 0) usdc.safeTransfer(recipient, fee);
        emit Spent(owner, key, payee, amount, fee, requestId, payloadHash, msg.sender == address(this), sandboxed);
    }

    function _sessionReason(address owner, Session storage s) private view returns (Reason) {
        if (!s.exists) return Reason.NO_SESSION;
        if (s.revoked) return Reason.REVOKED;
        if (s.tripped) return Reason.TRIPPED;
        if (frozen[owner]) return Reason.FROZEN;
        if (block.timestamp >= s.policy.expiry) return Reason.KEY_EXPIRED;
        return Reason.NONE;
    }

    function _usageReason(
        address owner, address payee, Session storage s, uint256 amount,
        uint256 pendingAmount, uint256 pendingCount
    ) private view returns (Reason, bool sandboxed) {
        Policy storage p = s.policy;
        if (amount > p.maxPerTx) return (Reason.OVER_PER_TX, false);
        if (!payeeAllowed[owner][payee]) {
            bool approved;
            if (p.mode != 0) {
                (bool available, uint256 score) = _registryScore(owner, payee);
                approved = available && score >= p.registryMinScore;
            }
            if (!approved) {
                if (p.mode != 2) return (Reason.PAYEE_NOT_ALLOWED, false);
                sandboxed = true;
                if (_exceeds(s.sandbox.sum(block.timestamp, 3600, 25), amount, pendingAmount, p.sandboxDailyCap)) {
                    return (Reason.SANDBOX_CAP, true);
                }
            }
        }
        if (_exceeds(s.daily.sum(block.timestamp, 3600, 25), amount, pendingAmount, p.dailyCap)) {
            return (Reason.DAILY_CAP, sandboxed);
        }
        uint256 n = uint256(p.velocityWindow) / 60 + 1;
        if (_exceeds(s.velocity.sumRecent(block.timestamp, 60, n, 61), amount, pendingAmount, p.velocityCap)) {
            return (Reason.VELOCITY_CAP, sandboxed);
        }
        if (_exceeds(s.velocityTx.sumRecent(block.timestamp, 60, n, 61), 1, pendingCount, p.velocityMaxTx)) {
            return (Reason.VELOCITY_TX_LIMIT, sandboxed);
        }
        if (_exceeds(0, amount, pendingAmount, _balances[owner])) {
            return (Reason.INSUFFICIENT_BALANCE, sandboxed);
        }
        return (Reason.NONE, sandboxed);
    }

    // Subtraction-based comparison avoids overflow even for untrusted preview inputs.
    function _exceeds(uint256 used, uint256 amount, uint256 pending, uint256 cap) private pure returns (bool) {
        if (used > cap) return true;
        cap -= used;
        if (pending > cap) return true;
        return amount > cap - pending;
    }

    function _registryScore(address owner, address payee) private view returns (bool available, uint256 score) {
        address source = registry[owner];
        if (source.code.length == 0) return (false, 0);
        try this.readRegistryScore(source, payee) returns (uint256 value) {
            return (true, value);
        } catch {
            // A broken source fails closed, even when registryMinScore is zero.
            return (false, 0);
        }
    }

    /// @notice Isolates registry calls and ABI decoding so malformed responses fail closed.
    function readRegistryScore(address source, address payee) external view onlySelf returns (uint256) {
        return IPayeeRegistry(source).scoreOf(payee);
    }

    /// @notice Previews policy checks with additional not-yet-settled usage.
    /// @dev Omits deadline, replay, signature and direct-spend floor checks. Already
    /// tripped sessions are rejected; PAYLOAD_REQUIRED and a future repeat trip
    /// cannot be predicted because this view's interface has no payloadHash.
    /// pendingAmount also consumes sandbox capacity only if this payee would be sandboxed.
    function previewSpend(
        address owner, address key, address payee, uint256 amount,
        uint256 pendingAmount, uint256 pendingCount
    ) external view returns (Reason) {
        if (amount == 0) return Reason.BAD_AMOUNT;
        Session storage s = _sessions[owner][key];
        Reason reason = _sessionReason(owner, s);
        if (reason != Reason.NONE) return reason;
        (reason,) = _usageReason(owner, payee, s, amount, pendingAmount, pendingCount);
        return reason;
    }

    /// @notice Returns current conservative sliding usage and lifecycle status.
    function usageOf(address owner, address key) external view returns (
        uint256 dailyUsed, uint256 velocityUsed, uint256 velocityTxUsed,
        uint256 sandboxUsed, uint256 totalSpent, bool tripped, bool revoked, uint64 expiry
    ) {
        Session storage s = _sessions[owner][key];
        uint256 n = uint256(s.policy.velocityWindow) / 60 + 1;
        return (
            s.daily.sum(block.timestamp, 3600, 25),
            s.velocity.sumRecent(block.timestamp, 60, n, 61),
            s.velocityTx.sumRecent(block.timestamp, 60, n, 61),
            s.sandbox.sum(block.timestamp, 3600, 25),
            s.totalSpent, s.tripped, s.revoked, s.policy.expiry
        );
    }

    /// @notice Returns the complete policy and existence/revocation/breaker flags.
    function getSession(address owner, address key) external view returns (
        Policy memory policy, bool exists, bool revoked, bool tripped
    ) {
        Session storage s = _sessions[owner][key];
        return (s.policy, s.exists, s.revoked, s.tripped);
    }

    /// @notice Returns whitelist membership and reputation (zero if the source is unavailable).
    function payeeStatus(address owner, address payee) external view returns (bool whitelisted, uint256 registryScore) {
        whitelisted = payeeAllowed[owner][payee];
        (, registryScore) = _registryScore(owner, payee);
    }

    /// @notice Returns the chain-aware EIP-712 domain separator used for vouchers.
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }
}
