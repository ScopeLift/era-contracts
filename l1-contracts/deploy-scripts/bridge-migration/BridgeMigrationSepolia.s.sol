// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BridgeMigrationNetworkConfig} from "./BridgeMigrationNetworkConfig.sol";
import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {SEPOLIA_CHAIN_ID} from "contracts/common/Config.sol";

abstract contract BridgeMigrationSepoliaConfig is BridgeMigrationNetworkConfig {
    uint256 internal constant CHAIN_ID = SEPOLIA_CHAIN_ID;
    string internal constant NETWORK_PREFIX = "SEPOLIA";
    address internal constant BRIDGED_ZK_TOKEN = 0x2569600E58850a0AaD61F7Dd2569516C3d909521;
    address internal constant SHARED_BEACON = 0xdc02065eFB949dd1a05b999E20aC005FA45D38aF;
    address internal constant EXPECTED_IMPLEMENTATION = 0x0C292f401c5dD61349FBd5729A5FDfDcd11D5648;

    function _getNetworkConfig() internal pure override returns (NetworkConfig memory) {
        return
            NetworkConfig({
                chainId: CHAIN_ID,
                networkPrefix: NETWORK_PREFIX,
                bridgedZkToken: BRIDGED_ZK_TOKEN,
                beacon: SHARED_BEACON,
                expectedImplementation: EXPECTED_IMPLEMENTATION
            });
    }
}

contract BridgeMigrationSepolia is DeployBridgedZkMigration, BridgeMigrationSepoliaConfig {}
