// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";

abstract contract DeployBridgedZkMigration is BridgeMigrationScript {
    BridgedStandardErc20V2 public implementation;

    function run() public virtual override {
        _validateTestOnlyExecution();
        NetworkConfig memory _config = _getValidatedNetworkConfig();
        IL1ZkToken _l1ZkToken = _getL1ZkToken(_config.networkPrefix);
        _validateL1ZkTokenInitialized(_l1ZkToken);
        _logTokenParams(_config.bridgedZkToken, _l1ZkToken);

        _log("[TEST ONLY] Creating the migration implementation in the test EVM");
        // Broadcasting is deliberately absent while deployment is locked.
        implementation = new BridgedStandardErc20V2(_config.bridgedZkToken, _l1ZkToken);

        _log(string.concat("Migration implementation: ", vm.toString(address(implementation))));
        _log("No proxy initializer is required. Generate the minter grant and beacon upgrade calldata separately.");
    }
}
