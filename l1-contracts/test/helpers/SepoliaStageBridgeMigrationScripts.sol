// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {SEPOLIA_CHAIN_ID} from "contracts/common/Config.sol";
import {BridgeMigrationNetworkConfig} from "deploy-scripts/bridge-migration/BridgeMigrationNetworkConfig.sol";
import {DeployBridgedZkMigration} from "deploy-scripts/bridge-migration/DeployBridgedZkMigration.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldata} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {SepoliaStageBridgeMigrationFixture as Stage} from "test/fixtures/SepoliaStageBridgeMigrationFixture.sol";

// The staging and public Era deployments share an L1 chain ID but use different tokens and beacons.
abstract contract SepoliaStageBridgeMigrationConfig is BridgeMigrationNetworkConfig {
    function _getNetworkConfig() internal pure override returns (NetworkConfig memory) {
        return
            NetworkConfig({
                chainId: SEPOLIA_CHAIN_ID,
                networkPrefix: Stage.NETWORK_PREFIX,
                bridgedZkToken: Stage.BRIDGED_ZK_TOKEN,
                beacon: Stage.SHARED_BEACON,
                expectedImplementation: Stage.EXPECTED_IMPLEMENTATION
            });
    }
}

contract DeploySepoliaStageBridgeMigration is DeployBridgedZkMigration, SepoliaStageBridgeMigrationConfig {}

contract GenerateSepoliaStageBridgeMigrationCalldata is
    GenerateBridgedZkMigrationUpgradeCalldata,
    SepoliaStageBridgeMigrationConfig
{}
