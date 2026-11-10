// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgehubL2TransactionRequest, L2Message} from "contracts/common/Messaging.sol";

// Records operator requests and accepts specific withdrawal messages in integration tests.
// Models transport and proof acceptance while retaining the real bridge token handling.
contract RecordingEraChain {
    // Thrown when a caller is not authorized to operate the modeled boundary.
    error RecordingEraChain__Unauthorized(address caller);

    // The real Bridgehub permitted to enqueue requests and query message acceptance.
    address public immutable BRIDGEHUB;
    // The test permitted to approve messages emitted by the Era router.
    address public immutable TEST_ADMIN;

    // The encoded L2 transaction requests received from Bridgehub.
    bytes[] private requests;
    // The exact withdrawal message hashes accepted by the simulated proof boundary.
    mapping(bytes32 withdrawalHash => bool accepted) private acceptedWithdrawals;

    constructor(address _bridgehub, address _testAdmin) {
        BRIDGEHUB = _bridgehub;
        TEST_ADMIN = _testAdmin;
    }

    // Returns the number of queued L2 requests.
    function requestCount() external view returns (uint256) {
        return requests.length;
    }

    // Returns the actual transaction request produced by the L1 bridge.
    function request(uint256 _index) external view returns (BridgehubL2TransactionRequest memory) {
        return abi.decode(requests[_index], (BridgehubL2TransactionRequest));
    }

    // Reports exact message acceptance; Merkle-proof bytes are deliberately ignored.
    function proveL2MessageInclusion(
        uint256 _batchNumber,
        uint256 _messageIndex,
        L2Message calldata _message,
        bytes32[] calldata
    ) external view returns (bool) {
        _revertIfCallerIsNotBridgehub();
        return acceptedWithdrawals[keccak256(abi.encode(_batchNumber, _messageIndex, _message))];
    }

    // Accepts an exact recorded message at the simulated inclusion-proof boundary.
    function acceptWithdrawal(uint256 _batchNumber, uint256 _messageIndex, L2Message calldata _message) external {
        if (msg.sender != TEST_ADMIN) {
            revert RecordingEraChain__Unauthorized(msg.sender);
        }
        acceptedWithdrawals[keccak256(abi.encode(_batchNumber, _messageIndex, _message))] = true;
    }

    // Queues the unmodified L2 request submitted by the real Bridgehub.
    function bridgehubRequestL2Transaction(BridgehubL2TransactionRequest calldata _request) external returns (bytes32) {
        _revertIfCallerIsNotBridgehub();
        requests.push(abi.encode(_request));
        return keccak256(abi.encode(block.chainid, requests.length, _request));
    }

    // Reverts unless the caller is the configured Bridgehub.
    function _revertIfCallerIsNotBridgehub() internal view {
        if (msg.sender != BRIDGEHUB) {
            revert RecordingEraChain__Unauthorized(msg.sender);
        }
    }
}
