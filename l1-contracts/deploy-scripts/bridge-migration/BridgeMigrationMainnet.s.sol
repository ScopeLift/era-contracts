// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";
import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {
    MAINNET_BRIDGED_TOKEN_BEACON,
    MAINNET_BRIDGED_TOKEN_PRE_MIGRATION_IMPLEMENTATION,
    MAINNET_BRIDGED_ZK_TOKEN,
    MAINNET_CHAIN_ID
} from "contracts/common/Config.sol";

abstract contract BridgeMigrationMainnetConfig is BridgeMigrationNetworkConfig {
    function _getNetworkConfig() internal pure override returns (NetworkConfig memory) {
        return
            NetworkConfig({
                chainId: MAINNET_CHAIN_ID,
                networkPrefix: "MAINNET",
                bridgedZkToken: MAINNET_BRIDGED_ZK_TOKEN,
                beacon: MAINNET_BRIDGED_TOKEN_BEACON,
                expectedImplementation: MAINNET_BRIDGED_TOKEN_PRE_MIGRATION_IMPLEMENTATION
            });
    }
}

contract BridgeMigrationMainnet is DeployBridgedZkMigration, BridgeMigrationMainnetConfig {}
