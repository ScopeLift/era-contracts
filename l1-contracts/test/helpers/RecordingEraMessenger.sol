// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// Records messages emitted by the real Era bridge for explicit delivery in tests.
// Replaces message transport, while the router and vault produce the recorded payloads.
contract RecordingEraMessenger {
    // An unmodified L2-to-L1 message with its emitting chain and caller.
    struct Message {
        uint256 chainId;
        address sender;
        bytes data;
    }

    // The ordered messages submitted to the simulated messenger.
    Message[] private messages;

    // Returns the number of recorded messages.
    function messageCount() external view returns (uint256) {
        return messages.length;
    }

    // Returns a complete recorded message.
    function message(uint256 _index) external view returns (Message memory) {
        return messages[_index];
    }

    // Records the exact L1 message supplied by the calling Era contract.
    function sendToL1(bytes calldata _message) external returns (bytes32) {
        messages.push(Message({chainId: block.chainid, sender: msg.sender, data: _message}));
        return keccak256(_message);
    }
}
