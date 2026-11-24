// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";
import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {
    SEPOLIA_BRIDGED_TOKEN_BEACON,
    SEPOLIA_BRIDGED_TOKEN_PRE_MIGRATION_IMPLEMENTATION,
    SEPOLIA_BRIDGED_ZK_TOKEN,
    SEPOLIA_CHAIN_ID
} from "contracts/common/Config.sol";

abstract contract BridgeMigrationSepoliaConfig is BridgeMigrationNetworkConfig {
    function _getNetworkConfig() internal pure override returns (NetworkConfig memory) {
        return
            NetworkConfig({
                chainId: SEPOLIA_CHAIN_ID,
                networkPrefix: "SEPOLIA",
                bridgedZkToken: SEPOLIA_BRIDGED_ZK_TOKEN,
                beacon: SEPOLIA_BRIDGED_TOKEN_BEACON,
                expectedImplementation: SEPOLIA_BRIDGED_TOKEN_PRE_MIGRATION_IMPLEMENTATION
            });
    }
}

contract BridgeMigrationSepolia is DeployBridgedZkMigration, BridgeMigrationSepoliaConfig {}
