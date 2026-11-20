// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";
import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {MAINNET_CHAIN_ID} from "contracts/common/Config.sol";

abstract contract BridgeMigrationMainnetConfig is BridgeMigrationNetworkConfig {
    uint256 internal constant CHAIN_ID = MAINNET_CHAIN_ID;
    string internal constant NETWORK_PREFIX = "MAINNET";
    address internal constant BRIDGED_ZK_TOKEN = 0x66A5cFB2e9c529f14FE6364Ad1075dF3a649C0A5;
    address internal constant SHARED_BEACON = 0xb3618AbcbA795588C43eA602dD0Cd6E952A85a6A;
    address internal constant EXPECTED_IMPLEMENTATION = 0xEA3c8d61A4B5476310975C13964a6Da6eF1dED49;

    function _getNetworkConfig() internal pure override returns (NetworkConfig memory) {
        return
            NetworkConfig({
                chainId: CHAIN_ID,
                networkPrefix: NETWORK_PREFIX,
                bridgedZkToken: BRIDGED_ZK_TOKEN,
                beacon: SHARED_BEACON,
                expectedImplementation: EXPECTED_IMPLEMENTATION
            });
    }
}

contract BridgeMigrationMainnet is DeployBridgedZkMigration, BridgeMigrationMainnetConfig {}
