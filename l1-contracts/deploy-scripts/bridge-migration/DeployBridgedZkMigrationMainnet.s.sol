// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {BridgeMigrationMainnet} from "./BridgeMigrationMainnet.sol";

contract DeployBridgedZkMigrationMainnet is DeployBridgedZkMigration, BridgeMigrationMainnet {
    function run() public override {
        DeployBridgedZkMigration.run();
    }

    function _getDeploymentParams() internal view override returns (DeploymentParams memory) {
        return _getMainnetDeploymentParams();
    }
}
