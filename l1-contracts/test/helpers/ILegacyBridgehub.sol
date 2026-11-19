// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {L2Message} from "contracts/common/Messaging.sol";

// Historical interface for the simulated inclusion query on the public Sepolia fork.
// Current v31 integration tests use IMessageVerification on the deployed MessageRoot.
interface ILegacyBridgehub {
    function proveL2MessageInclusion(
        uint256 _chainId,
        uint256 _batchNumber,
        uint256 _messageIndex,
        L2Message calldata _message,
        bytes32[] calldata _proof
    ) external view returns (bool);
}
