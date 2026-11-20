// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable reason-string, gas-custom-errors
import {IAccessControl} from "@openzeppelin/contracts-v4/access/IAccessControl.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";

abstract contract GenerateBridgedZkMigrationUpgradeCalldata is BridgeMigrationScript {
    address public roleGrantTarget;
    bytes public roleGrantCalldata;
    bytes32 public roleGrantAdminRole;
    address public roleGrantSender;
    address public beaconUpgradeTarget;
    bytes public beaconUpgradeCalldata;
    address public beaconOwner;
    bytes32 public implementationCodeHash;

    function run() public virtual override {
        _validateTestOnlyExecution();
        DeploymentParams memory _params = _getDeploymentParams();
        DeploymentValidation memory _validation = _validateDeploymentParams(_params);
        BridgedStandardErc20V2 _implementation = _getImplementation();
        _generateUpgradeCalldata(_params, _implementation, _validation);
    }

    function run(BridgedStandardErc20V2 _implementation) public {
        _validateTestOnlyExecution();
        DeploymentParams memory _params = _getDeploymentParams();
        DeploymentValidation memory _validation = _validateDeploymentParams(_params);
        _generateUpgradeCalldata(_params, _implementation, _validation);
    }

    function _getImplementation() internal view returns (BridgedStandardErc20V2) {
        return
            BridgedStandardErc20V2(
                vm.envAddress(string.concat(_getNetworkConfig().networkPrefix, "_BRIDGE_MIGRATION_IMPLEMENTATION"))
            );
    }

    function _generateUpgradeCalldata(
        DeploymentParams memory _params,
        BridgedStandardErc20V2 _implementation,
        DeploymentValidation memory _validation
    ) internal {
        _validateImplementationBytecode(_params, _implementation);
        _logDeploymentParams(_params, _validation.beaconOwner);
        implementationCodeHash = address(_implementation).codehash;
        _log(string.concat("New migration implementation: ", vm.toString(address(_implementation))));
        _log(string.concat("Validated implementation code hash: ", vm.toString(implementationCodeHash)));

        roleGrantTarget = address(_params.l1ZkToken);
        roleGrantCalldata = abi.encodeCall(
            IAccessControl.grantRole,
            (_validation.minterRole, address(_params.bridgedZkToken))
        );
        roleGrantAdminRole = _validation.minterAdminRole;
        roleGrantSender = _params.minterRoleAdmin;
        beaconUpgradeTarget = address(_params.beacon);
        beaconUpgradeCalldata = abi.encodeCall(UpgradeableBeacon.upgradeTo, (address(_implementation)));
        beaconOwner = _validation.beaconOwner;

        // These are governance payloads, not deployer transactions. No broadcast is opened.
        _log("[1/2] Grant the bridged ZK proxy the L1 token's minter role before activating migration");
        _log(string.concat("  Required sender role: ", vm.toString(roleGrantAdminRole)));
        _log(string.concat("  Required sender: ", vm.toString(roleGrantSender)));
        _log(string.concat("  Target: ", vm.toString(roleGrantTarget)));
        _log(string.concat("  Calldata: ", vm.toString(roleGrantCalldata)));
        _log("[2/2] Upgrade the shared beacon through its owner's governance process");
        _log(string.concat("  Required sender: ", vm.toString(beaconOwner)));
        _log(string.concat("  Target: ", vm.toString(beaconUpgradeTarget)));
        _log(string.concat("  Calldata: ", vm.toString(beaconUpgradeCalldata)));
        _log("Both calls have zero ETH value. No initializer or metadata reinitializer is needed.");
    }

    function _validateImplementationBytecode(
        DeploymentParams memory _params,
        BridgedStandardErc20V2 _implementation
    ) internal {
        if (address(_implementation).code.length == 0) {
            revert(
                "BridgeMigrationScript: migration implementation has no code; deploy it before generating upgrade calldata"
            );
        }
        // Simulation-only reference: never broadcast this deployment or include it in governance calldata.
        // Comparing runtime code also rejects proxies that forward the correct immutable getters.
        BridgedStandardErc20V2 _reference = new BridgedStandardErc20V2(
            address(_params.bridgedZkToken),
            _params.l1ZkToken
        );
        if (address(_implementation).codehash != address(_reference).codehash) {
            revert(
                "GenerateBridgedZkMigrationUpgradeCalldata: implementation bytecode does not match this build; "
                "use the direct implementation deployed with this checkout and compiler settings"
            );
        }
    }
}
