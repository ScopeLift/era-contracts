// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable no-console, reason-string, gas-custom-errors
import {VmSafe} from "forge-std/Vm.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20Metadata} from "@openzeppelin/contracts-v4/token/ERC20/extensions/IERC20Metadata.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";

abstract contract BridgeMigrationScript is BridgeMigrationNetworkConfig {
    error BridgeMigrationScript__InvalidMinterRoleAdmin(address minterRoleAdmin, bytes32 requiredRole);
    error BridgeMigrationScript__WrongNetwork(uint256 expectedChainId, uint256 actualChainId);

    bytes32 internal constant BEACON_SLOT = 0xa3f0ad74e5423aebfd80d3ef4346578335a9a72aeaee59ff6cb3582b35133d50;

    bool internal isLogging = true;

    function run() public virtual;

    function disableLogging() public {
        isLogging = false;
    }

    function _getValidatedNetworkConfig() internal view returns (NetworkConfig memory _config) {
        _config = _getNetworkConfig();
        if (block.chainid != _config.chainId) {
            revert BridgeMigrationScript__WrongNetwork(_config.chainId, block.chainid);
        }
    }

    function _getL1ZkToken(string memory _networkPrefix) internal view returns (IL1ZkToken) {
        return IL1ZkToken(vm.envAddress(string.concat(_networkPrefix, "_L1_ZK_TOKEN")));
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

    function _logTokenParams(address _bridgedZkToken, IL1ZkToken _l1ZkToken) internal view {
        _log(string.concat("Chain ID: ", vm.toString(block.chainid)));
        _log(string.concat("Bridged ZK proxy: ", vm.toString(_bridgedZkToken)));
        _log(string.concat("L1 ZK token: ", vm.toString(address(_l1ZkToken))));
    }

    function _validateL1ZkTokenInitialized(IL1ZkToken _l1ZkToken) internal view {
        if (bytes(IERC20Metadata(address(_l1ZkToken)).name()).length == 0) {
            revert(
                "BridgeMigrationScript: the L1 token is not initialized; initialize it before deploying the migration"
            );
        }
    }
}
