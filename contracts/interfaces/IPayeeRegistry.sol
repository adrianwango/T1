// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice Reputation interface shared by curated registries and Kyro-style adapters.
interface IPayeeRegistry {
    /// @notice Returns the current reputation score of a payee.
    function scoreOf(address payee) external view returns (uint256);
}
