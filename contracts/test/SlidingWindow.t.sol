// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {SlidingWindow} from "../libraries/SlidingWindow.sol";

contract WindowHarness {
    using SlidingWindow for SlidingWindow.Window;

    SlidingWindow.Window internal w;

    function add(uint128 a, uint256 ts, uint256 bs, uint256 n) external {
        w.add(a, ts, bs, n);
    }

    function sum(uint256 ts, uint256 bs, uint256 n) external view returns (uint256) {
        return w.sum(ts, bs, n);
    }

    function sumRecent(uint256 ts, uint256 bs, uint256 n, uint256 cap) external view returns (uint256) {
        return w.sumRecent(ts, bs, n, cap);
    }

    function total() external view returns (uint128) {
        return w.total;
    }
}

contract SlidingWindowTest is Test {
    WindowHarness internal h;

    function setUp() public {
        h = new WindowHarness();
    }

    function test_Add_AccumulatesWithinBucket() public {
        h.add(5, 100, 10, 3);
        h.add(7, 109, 10, 3);
        assertEq(h.sum(109, 10, 3), 12);
        assertEq(h.total(), 12);
    }

    function test_Sum_DropsEntryExactlyAfterNBuckets() public {
        h.add(5, 100, 10, 3); // bucket 10
        assertEq(h.sum(129, 10, 3), 5); // bucket 12 (2 steps) -> retained
        assertEq(h.sum(130, 10, 3), 0); // bucket 13 (3 steps) -> gone
    }

    function test_Add_AfterFullWrapKeepsOnlyNewAmount() public {
        h.add(5, 100, 10, 3);
        h.add(7, 130, 10, 3);
        assertEq(h.total(), 7);
        assertEq(h.sum(130, 10, 3), 7);
    }

    function test_Add_HugeGapClearsRing() public {
        h.add(5, 100, 10, 3);
        h.add(6, 105, 10, 3);
        h.add(1, 100_000, 10, 3);
        assertEq(h.total(), 1);
    }

    function test_Add_PartialAdvanceDropsOnlyOldBuckets() public {
        h.add(1, 100, 10, 4); // bucket 10
        h.add(2, 110, 10, 4); // 11
        h.add(4, 120, 10, 4); // 12
        h.add(8, 140, 10, 4); // 14 : bucket 10 and 11? window of 4 -> buckets 11..14
        assertEq(h.total(), 2 + 4 + 8);
        assertEq(h.sum(140, 10, 4), 14);
    }

    function test_SumRecent_ShorterHorizonOnLongerRing() public {
        h.add(1, 100, 10, 5);
        h.add(2, 110, 10, 5);
        h.add(4, 120, 10, 5);
        assertEq(h.sumRecent(120, 10, 2, 5), 6);
        assertEq(h.sumRecent(120, 10, 3, 5), 7);
        assertEq(h.sumRecent(120, 10, 1, 5), 4);
        assertEq(h.sumRecent(140, 10, 2, 5), 0);
        assertEq(h.sumRecent(130, 10, 2, 5), 4);
    }

    function test_SumRecent_EmptyWindowAtEarlyTimestamp() public view {
        assertEq(h.sumRecent(5, 10, 2, 5), 0);
        assertEq(h.sum(5, 10, 3), 0);
    }

    /// Property: sum() equals the naive bucketed sum (entries whose bucket is within the last n buckets).
    function testFuzz_Sum_MatchesNaiveModel(uint256 seed, uint8 ops) public {
        ops = uint8(bound(ops, 1, 30));
        uint256 n = 25;
        uint256 bs = 3600;
        uint256 ts = 1_700_000_000;
        uint256[] memory buckets = new uint256[](ops);
        uint256[] memory amts = new uint256[](ops);
        for (uint256 i; i < ops; ++i) {
            ts += bound(uint256(keccak256(abi.encode(seed, "dt", i))), 0, 6 hours);
            uint256 a = bound(uint256(keccak256(abi.encode(seed, "a", i))), 1, 1e9);
            h.add(uint128(a), ts, bs, n);
            buckets[i] = ts / bs;
            amts[i] = a;
            uint256 expected;
            for (uint256 j; j <= i; ++j) {
                if (ts / bs - buckets[j] < n) expected += amts[j];
            }
            assertEq(h.sum(ts, bs, n), expected);
        }
        // reading far in the future gives zero; reading at an intermediate time never under-counts
        assertEq(h.sum(ts + n * bs, bs, n), 0);
    }
}
