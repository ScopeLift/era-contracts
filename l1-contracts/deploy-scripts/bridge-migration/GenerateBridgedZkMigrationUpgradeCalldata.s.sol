// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable reason-string, gas-custom-errors
import {IAccessControl} from "@openzeppelin/contracts-v4/access/IAccessControl.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";

abstract contract GenerateBridgedZkMigrationUpgradeCalldata is BridgeMigrationScript {
    struct UpgradeParams {
        address bridgedZkToken;
        UpgradeableBeacon beacon;
        address expectedImplementation;
        IL1ZkToken l1ZkToken;
        address minterRoleAdmin;
    }

    struct UpgradeValidation {
        bytes32 minterRole;
        bytes32 minterAdminRole;
        address beaconOwner;
    }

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
        NetworkConfig memory _config = _getValidatedNetworkConfig();
        UpgradeParams memory _params = _getUpgradeParams(_config);
        UpgradeValidation memory _validation = _validateUpgradeParams(_params);
        BridgedStandardErc20V2 _implementation = _getImplementation(_config.networkPrefix);
        _generateUpgradeCalldata(_params, _implementation, _validation);
    }

    function run(BridgedStandardErc20V2 _implementation) public {
        _validateTestOnlyExecution();
        UpgradeParams memory _params = _getUpgradeParams(_getValidatedNetworkConfig());
        UpgradeValidation memory _validation = _validateUpgradeParams(_params);
        _generateUpgradeCalldata(_params, _implementation, _validation);
    }

    function _getUpgradeParams(NetworkConfig memory _config) internal view returns (UpgradeParams memory) {
        return
            UpgradeParams({
                bridgedZkToken: _config.bridgedZkToken,
                beacon: UpgradeableBeacon(_config.beacon),
                expectedImplementation: _config.expectedImplementation,
                l1ZkToken: _getL1ZkToken(_config.networkPrefix),
                minterRoleAdmin: vm.envAddress(string.concat(_config.networkPrefix, "_MINTER_ROLE_ADMIN"))
            });
    }

    function _getImplementation(string memory _networkPrefix) internal view returns (BridgedStandardErc20V2) {
        return BridgedStandardErc20V2(vm.envAddress(string.concat(_networkPrefix, "_BRIDGE_MIGRATION_IMPLEMENTATION")));
    }

    function _validateUpgradeParams(
        UpgradeParams memory _params
    ) internal view returns (UpgradeValidation memory _validation) {
        if (address(_params.beacon).code.length == 0) {
            revert("BridgeMigrationScript: the configured beacon has no code");
        }
        address _proxyBeacon = address(uint160(uint256(vm.load(_params.bridgedZkToken, BEACON_SLOT))));
        if (_proxyBeacon != address(_params.beacon)) {
            revert("BridgeMigrationScript: the bridged token does not use the configured beacon; review its proxy");
        }
        if (_params.beacon.implementation() != _params.expectedImplementation) {
            revert(
                "BridgeMigrationScript: the beacon implementation has changed; review the upgrade before proceeding"
            );
        }
        _validation.beaconOwner = _params.beacon.owner();
        if (_validation.beaconOwner == address(0)) {
            revert("BridgeMigrationScript: the beacon has no owner and cannot be upgraded");
        }
        _validateL1ZkTokenInitialized(_params.l1ZkToken);
        _validation.minterRole = _params.l1ZkToken.MINTER_ROLE();
        _validation.minterAdminRole = _params.l1ZkToken.getRoleAdmin(_validation.minterRole);
        if (
            _params.minterRoleAdmin == address(0) ||
            !_params.l1ZkToken.hasRole(_validation.minterAdminRole, _params.minterRoleAdmin)
        ) {
            revert BridgeMigrationScript__InvalidMinterRoleAdmin(_params.minterRoleAdmin, _validation.minterAdminRole);
        }
    }

    function _generateUpgradeCalldata(
        UpgradeParams memory _params,
        BridgedStandardErc20V2 _implementation,
        UpgradeValidation memory _validation
    ) internal {
        _validateImplementationBytecode(_params, _implementation);
        _logTokenParams(_params.bridgedZkToken, _params.l1ZkToken);
        _log(string.concat("Shared beacon: ", vm.toString(address(_params.beacon))));
        _log(string.concat("Beacon owner: ", vm.toString(_validation.beaconOwner)));
        _log(string.concat("Expected current implementation: ", vm.toString(_params.expectedImplementation)));
        implementationCodeHash = address(_implementation).codehash;
        _log(string.concat("New migration implementation: ", vm.toString(address(_implementation))));
        _log(string.concat("Validated implementation code hash: ", vm.toString(implementationCodeHash)));

        roleGrantTarget = address(_params.l1ZkToken);
        roleGrantCalldata = abi.encodeCall(IAccessControl.grantRole, (_validation.minterRole, _params.bridgedZkToken));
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
        UpgradeParams memory _params,
        BridgedStandardErc20V2 _implementation
    ) internal {
        if (address(_implementation).code.length == 0) {
            revert(
                "BridgeMigrationScript: migration implementation has no code; deploy it before generating upgrade calldata"
            );
        }
        // Simulation-only reference: never broadcast this deployment or include it in governance calldata.
        // Comparing runtime code also rejects proxies that forward the correct immutable getters.
        BridgedStandardErc20V2 _reference = new BridgedStandardErc20V2(_params.bridgedZkToken, _params.l1ZkToken);
        if (address(_implementation).codehash != address(_reference).codehash) {
            revert(
                "GenerateBridgedZkMigrationUpgradeCalldata: implementation bytecode does not match this build; "
                "use the direct implementation deployed with this checkout and compiler settings"
            );
        }
    }
}
