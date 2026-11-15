// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// Supplies the external chain environment to the real Era tracker in the local EVM.
contract RecordingEraSystemContext {
    uint256 public immutable SETTLEMENT_LAYER_CHAIN_ID;

    constructor(uint256 _settlementLayerChainId) {
        SETTLEMENT_LAYER_CHAIN_ID = _settlementLayerChainId;
    }

    function currentSettlementLayerChainId() external view returns (uint256) {
        return SETTLEMENT_LAYER_CHAIN_ID;
    }
}
