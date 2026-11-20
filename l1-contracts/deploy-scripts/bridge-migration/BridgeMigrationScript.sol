// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable no-console, reason-string, gas-custom-errors
import {VmSafe} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {IERC20Metadata} from "@openzeppelin/contracts-v4/token/ERC20/extensions/IERC20Metadata.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";

abstract contract BridgeMigrationScript is BridgeMigrationNetworkConfig {
    error BridgeMigrationScript__InvalidMinterRoleAdmin(address minterRoleAdmin, bytes32 requiredRole);
    error BridgeMigrationScript__WrongNetwork(uint256 expectedChainId, uint256 actualChainId);

    struct DeploymentParams {
        BridgedStandardERC20 bridgedZkToken;
        UpgradeableBeacon beacon;
        address expectedImplementation;
        IL1ZkToken l1ZkToken;
        address minterRoleAdmin;
    }

    struct DeploymentValidation {
        bytes32 minterRole;
        bytes32 minterAdminRole;
        address beaconOwner;
    }

    bytes32 internal constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;

    bool internal isLogging = true;

    function run() public virtual;

    function disableLogging() public {
        isLogging = false;
    }

    function _getDeploymentParams() internal view returns (DeploymentParams memory) {
        NetworkConfig memory _config = _getNetworkConfig();
        if (block.chainid != _config.chainId) {
            revert BridgeMigrationScript__WrongNetwork(_config.chainId, block.chainid);
        }
        return
            DeploymentParams({
                bridgedZkToken: BridgedStandardERC20(_config.bridgedZkToken),
                beacon: UpgradeableBeacon(_config.beacon),
                expectedImplementation: _config.expectedImplementation,
                l1ZkToken: IL1ZkToken(vm.envAddress(string.concat(_config.networkPrefix, "_L1_ZK_TOKEN"))),
                minterRoleAdmin: vm.envAddress(string.concat(_config.networkPrefix, "_MINTER_ROLE_ADMIN"))
            });
    }

    function _validateTestOnlyExecution() internal view {
        // Hard development lock. There is deliberately no environment variable or CLI opt-out.
        if (!vm.isContext(VmSafe.ForgeContext.TestGroup)) {
            revert(
                "BridgeMigrationScript: deployment is disabled; these scripts may only run inside Foundry tests. "
                "Enabling deployment requires an explicitly reviewed source change"
            );
        }
    }

    function _log(string memory _message) internal view {
        if (isLogging) {
            console2.log(_message);
        }
    }

    function _logDeploymentParams(DeploymentParams memory _params, address _beaconOwner) internal view {
        _log(string.concat("Chain ID: ", vm.toString(block.chainid)));
        _log(string.concat("Bridged ZK proxy: ", vm.toString(address(_params.bridgedZkToken))));
        _log(string.concat("L1 ZK token: ", vm.toString(address(_params.l1ZkToken))));
        _log(string.concat("Shared beacon: ", vm.toString(address(_params.beacon))));
        _log(string.concat("Beacon owner: ", vm.toString(_beaconOwner)));
        _log(string.concat("Expected current implementation: ", vm.toString(_params.expectedImplementation)));
    }

    function _validateDeploymentParams(
        DeploymentParams memory _params
    ) internal view returns (DeploymentValidation memory _validation) {
        if (address(_params.bridgedZkToken).code.length == 0 || address(_params.beacon).code.length == 0) {
            revert("BridgeMigrationScript: bridged token or beacon has no code; check the network configuration");
        }
        if (
            address(_params.l1ZkToken).code.length == 0 || address(_params.l1ZkToken) == address(_params.bridgedZkToken)
        ) {
            revert("BridgeMigrationScript: the L1 token must be a deployed governance token distinct from bridged ZK");
        }
        address _proxyBeacon = address(uint160(uint256(vm.load(address(_params.bridgedZkToken), BEACON_SLOT))));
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
        if (_params.bridgedZkToken.decimals() != IERC20Metadata(address(_params.l1ZkToken)).decimals()) {
            revert("BridgeMigrationScript: token decimals differ; one-for-one migration would change token value");
        }
        if (bytes(IERC20Metadata(address(_params.l1ZkToken)).name()).length == 0) {
            revert(
                "BridgeMigrationScript: the L1 token is not initialized; initialize it before deploying the migration"
            );
        }
        _validation.minterRole = _params.l1ZkToken.MINTER_ROLE();
        _validation.minterAdminRole = _params.l1ZkToken.getRoleAdmin(_validation.minterRole);
        if (
            _params.minterRoleAdmin == address(0) ||
            !_params.l1ZkToken.hasRole(_validation.minterAdminRole, _params.minterRoleAdmin)
        ) {
            revert BridgeMigrationScript__InvalidMinterRoleAdmin(_params.minterRoleAdmin, _validation.minterAdminRole);
        }
    }

    function _validateImplementation(
        DeploymentParams memory _params,
        BridgedStandardErc20V2 _implementation
    ) internal view {
        if (address(_implementation).code.length == 0) {
            revert(
                "BridgeMigrationScript: migration implementation has no code; deploy it before generating upgrade calldata"
            );
        }
        if (
            _implementation.BRIDGED_ZK_TOKEN() != address(_params.bridgedZkToken) ||
            address(_implementation.L1_ZK_TOKEN()) != address(_params.l1ZkToken)
        ) {
            revert(
                "BridgeMigrationScript: implementation immutables do not match this deployment; use the correct address"
            );
        }
    }
}
