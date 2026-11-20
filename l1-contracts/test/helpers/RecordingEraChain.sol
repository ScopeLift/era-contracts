// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgehubL2TransactionRequest} from "contracts/common/Messaging.sol";
import {L1MessageRoot} from "contracts/core/message-root/L1MessageRoot.sol";

// Models the external chain operator: submits batch roots and records return requests.
// Message inclusion proofs are still verified by the production L1MessageRoot.
contract RecordingEraChain {
    // Thrown when a caller is not authorized to operate the modeled boundary.
    error RecordingEraChain__Unauthorized(address caller);
    error RecordingEraChain__InvalidBridgehubBinding(address bridgehub);

    // The test permitted to submit batch roots for messages emitted by the Era router.
    address public immutable TEST_ADMIN;
    uint256 public immutable CHAIN_ID;
    bytes32 public immutable BASE_TOKEN_ASSET_ID;

    address private bridgehub;

    // The encoded L2 transaction requests received from Bridgehub.
    bytes[] private requests;

    constructor(address _testAdmin, uint256 _chainId, bytes32 _baseTokenAssetId) {
        TEST_ADMIN = _testAdmin;
        CHAIN_ID = _chainId;
        BASE_TOKEN_ASSET_ID = _baseTokenAssetId;
    }

    function bindBridgehub(address _bridgehub) external {
        if (msg.sender != TEST_ADMIN) {
            revert RecordingEraChain__Unauthorized(msg.sender);
        }
        if (bridgehub != address(0) || _bridgehub.code.length == 0) {
            revert RecordingEraChain__InvalidBridgehubBinding(_bridgehub);
        }
        bridgehub = _bridgehub;
    }

    // Returns the number of queued L2 requests.
    function requestCount() external view returns (uint256) {
        return requests.length;
    }

    // Returns the actual transaction request produced by the L1 bridge.
    function request(uint256 _index) external view returns (BridgehubL2TransactionRequest memory) {
        return abi.decode(requests[_index], (BridgehubL2TransactionRequest));
    }

    function getChainId() external view returns (uint256) {
        return CHAIN_ID;
    }

    function getChainTypeManager() external view returns (address) {
        return TEST_ADMIN;
    }

    function getAdmin() external view returns (address) {
        return TEST_ADMIN;
    }

    function getBaseTokenAssetId() external view returns (bytes32) {
        return BASE_TOKEN_ASSET_ID;
    }

    function getBridgehub() external view returns (address) {
        return bridgehub;
    }

    function getTotalBatchesExecuted() external pure returns (uint256) {
        return 0;
    }

    // Represents the operator submitting a proven batch, without simulating rollup execution.
    function publishBatchRoot(address _messageRoot, uint256 _batchNumber, bytes32 _root) external {
        if (msg.sender != TEST_ADMIN) {
            revert RecordingEraChain__Unauthorized(msg.sender);
        }
        L1MessageRoot(_messageRoot).addChainBatchRoot(CHAIN_ID, _batchNumber, _root);
    }

    // Queues the unmodified L2 request submitted by the real Bridgehub.
    function bridgehubRequestL2Transaction(BridgehubL2TransactionRequest calldata _request) external returns (bytes32) {
        _revertIfCallerIsNotBridgehub();
        requests.push(abi.encode(_request));
        return keccak256(abi.encode(block.chainid, requests.length, _request));
    }

    // Reverts unless the caller is the configured Bridgehub.
    function _revertIfCallerIsNotBridgehub() internal view {
        if (msg.sender != bridgehub) {
            revert RecordingEraChain__Unauthorized(msg.sender);
        }
    }
}
