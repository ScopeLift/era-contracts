// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GenerateBridgedZkMigrationUpgradeCalldata} from "./GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {BridgeMigrationMainnet} from "./BridgeMigrationMainnet.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";

contract GenerateBridgedZkMigrationUpgradeCalldataMainnet is
    GenerateBridgedZkMigrationUpgradeCalldata,
    BridgeMigrationMainnet
{
    function run() public override {
        GenerateBridgedZkMigrationUpgradeCalldata.run();
    }

    function _getDeploymentParams() internal view override returns (DeploymentParams memory) {
        return _getMainnetDeploymentParams();
    }

    function _getImplementation() internal view override returns (BridgedStandardErc20V2) {
        return BridgedStandardErc20V2(vm.envAddress(string.concat(NETWORK_PREFIX, "_BRIDGE_MIGRATION_IMPLEMENTATION")));
    }
}
