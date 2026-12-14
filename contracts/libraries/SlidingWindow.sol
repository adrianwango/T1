// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice Conservative bucketed sliding windows, never midnight-UTC resets.
/// @dev Use n = windowSeconds / bucketSize + 1: including the entire oldest
/// bucket ensures the effective window is never shorter than requested.
/// Parameters must be nonzero and consistent for a particular stored ring.
/// Production callers use at most 61 slots and monotonically increasing time.
library SlidingWindow {
    struct Window {
        uint64 head;
        uint128 total;
        mapping(uint256 => uint128) ring;
    }

    /// @notice Advances at most n slots, then records amount in the current bucket.
    function add(Window storage w, uint128 amount, uint256 timestamp, uint256 bucketSize, uint256 n)
        internal
    {
        uint256 cur = timestamp / bucketSize;
        uint256 head = w.head;
        uint256 steps = cur - head;
        if (steps > n) steps = n;
        for (uint256 i = 1; i <= steps; ++i) {
            uint256 slot = (head + i) % n;
            w.total -= w.ring[slot];
            delete w.ring[slot];
        }
        w.head = uint64(cur);
        w.ring[cur % n] += amount;
        w.total += amount;
    }

    /// @notice Simulates advancement without modifying the ring.
    function sum(Window storage w, uint256 timestamp, uint256 bucketSize, uint256 n)
        internal view returns (uint256 total)
    {
        uint256 cur = timestamp / bucketSize;
        uint256 head = w.head;
        uint256 steps = cur - head;
        if (steps >= n) return 0;
        total = w.total;
        for (uint256 i = 1; i <= steps; ++i) {
            total -= w.ring[(head + i) % n];
        }
    }

    /// @notice Reads a shorter horizon from a fixed-capacity ring.
    /// @dev Velocity history is always written with capacity 61. Reading n =
    /// velocityWindow/60 + 1 retains correct history after policy updates,
    /// without changing modulus, resetting windows, or losing older buckets.
    /// Requires 0 < n <= capacity; the vault bounds capacity at 61.
    function sumRecent(
        Window storage w,
        uint256 timestamp,
        uint256 bucketSize,
        uint256 n,
        uint256 capacity
    ) internal view returns (uint256 total) {
        uint256 cur = timestamp / bucketSize;
        uint256 head = w.head;
        if (cur - head >= n) return 0;
        for (uint256 age = cur - head; age < n && age <= cur; ++age) {
            total += w.ring[(cur - age) % capacity];
        }
    }
}
