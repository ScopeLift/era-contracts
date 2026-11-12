// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {BridgeMigrationSepolia} from "./BridgeMigrationSepolia.sol";

contract DeployBridgedZkMigrationSepolia is DeployBridgedZkMigration, BridgeMigrationSepolia {
    function run() public override {
        DeployBridgedZkMigration.run();
    }

    function _getDeploymentParams() internal view override returns (DeploymentParams memory) {
        return _getSepoliaDeploymentParams();
    }
}
