// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IPayeeRegistry} from "./interfaces/IPayeeRegistry.sol";

/// @notice Registrar-curated IPayeeRegistry; a Kyro-style reputation adapter can
/// replace it for any vault owner through FlowCapVault.setRegistry.
contract PayeeRegistry is Ownable2Step, IPayeeRegistry {
    mapping(address => uint256) private _scores;

    error LengthMismatch();
    error BatchTooLarge();

    event ScoreSet(address indexed payee, uint256 score);

    /// @notice Initializes the registrar; ownership transfers require acceptance.
    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @notice Sets one payee's reputation score.
    function setScore(address payee, uint256 score) external onlyOwner {
        _setScore(payee, score);
    }

    /// @notice Sets up to 100 payee scores atomically.
    function setScores(address[] calldata payees, uint256[] calldata scores) external onlyOwner {
        if (payees.length != scores.length) revert LengthMismatch();
        if (payees.length > 100) revert BatchTooLarge();
        for (uint256 i; i < payees.length; ++i) {
            _setScore(payees[i], scores[i]);
        }
    }

    /// @notice Returns the payee's score, or zero if not curated.
    function scoreOf(address payee) external view override returns (uint256) {
        return _scores[payee];
    }

    function _setScore(address payee, uint256 score) private {
        _scores[payee] = score;
        emit ScoreSet(payee, score);
    }
}
