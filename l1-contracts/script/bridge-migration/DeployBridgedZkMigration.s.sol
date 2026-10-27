// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20Migration} from "contracts/bridge/BridgedStandardErc20Migration.sol";

abstract contract DeployBridgedZkMigration is BridgeMigrationScript {
    BridgedStandardErc20Migration public implementation;

    function run() public virtual override {
        _validateTestOnlyExecution();
        DeploymentParams memory _params = _getDeploymentParams();
        _validateDeploymentParams(_params);
        _logDeploymentParams(_params);

        _log("[TEST ONLY] Creating the migration implementation in the test EVM");
        // Broadcasting is deliberately absent while deployment is locked.
        implementation = new BridgedStandardErc20Migration(address(_params.bridgedZkToken), _params.l1ZkToken);

        _validateImplementation(_params, implementation);
        _log(string.concat("Migration implementation: ", vm.toString(address(implementation))));
        _log("No proxy initializer is required. Prepare the minter grant and beacon upgrade separately.");
    }
}
