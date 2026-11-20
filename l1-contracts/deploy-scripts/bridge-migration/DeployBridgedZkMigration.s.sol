// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable reason-string, gas-custom-errors
import {VmSafe} from "forge-std/Vm.sol";
import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";

abstract contract DeployBridgedZkMigration is BridgeMigrationScript {
    BridgedStandardErc20V2 public implementation;

    function run() public virtual override {
        NetworkConfig memory _config = _getValidatedNetworkConfig();
        IL1ZkToken _l1ZkToken = _getL1ZkToken(_config.networkPrefix);
        _validateL1ZkTokenInitialized(_l1ZkToken);
        _logTokenParams(_config.bridgedZkToken, _l1ZkToken);

        // Forge can submit a recorded dry run with --resume without running this gate again.
        if (!vm.isContext(VmSafe.ForgeContext.TestGroup) && !vm.envOr("BRIDGE_MIGRATION_ALLOW_BROADCAST", false)) {
            revert("DeployBridgedZkMigration: set BRIDGE_MIGRATION_ALLOW_BROADCAST=true to record the deployment");
        }
        vm.broadcast();
        implementation = new BridgedStandardErc20V2(_config.bridgedZkToken, _l1ZkToken);

        _log(string.concat("Migration implementation: ", vm.toString(address(implementation))));
        _log("No proxy initializer is required. Generate the minter grant and beacon upgrade calldata separately.");
    }
}
