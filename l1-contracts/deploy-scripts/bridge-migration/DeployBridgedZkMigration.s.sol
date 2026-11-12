// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";

abstract contract DeployBridgedZkMigration is BridgeMigrationScript {
    BridgedStandardErc20V2 public implementation;

    function run() public virtual override {
        _validateTestOnlyExecution();
        DeploymentParams memory _params = _getDeploymentParams();
        DeploymentValidation memory _validation = _validateDeploymentParams(_params);
        _logDeploymentParams(_params, _validation.beaconOwner);

        _log("[TEST ONLY] Creating the migration implementation in the test EVM");
        // Broadcasting is deliberately absent while deployment is locked.
        implementation = new BridgedStandardErc20V2(address(_params.bridgedZkToken), _params.l1ZkToken);

        _validateImplementation(_params, implementation);
        _log(string.concat("Migration implementation: ", vm.toString(address(implementation))));
        _log("No proxy initializer is required. Generate the minter grant and beacon upgrade calldata separately.");
    }
}
