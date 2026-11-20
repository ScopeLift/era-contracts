// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script} from "forge-std/Script.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {SEPOLIA_CHAIN_ID} from "contracts/common/Config.sol";

abstract contract BridgeMigrationSepolia is Script {
    uint256 internal constant CHAIN_ID = SEPOLIA_CHAIN_ID;
    string internal constant NETWORK_PREFIX = "SEPOLIA";
    address internal constant BRIDGED_ZK_TOKEN = 0x2569600E58850a0AaD61F7Dd2569516C3d909521;
    address internal constant SHARED_BEACON = 0xdc02065eFB949dd1a05b999E20aC005FA45D38aF;
    address internal constant EXPECTED_IMPLEMENTATION = 0x0C292f401c5dD61349FBd5729A5FDfDcd11D5648;

    function _getSepoliaDeploymentParams() internal view returns (BridgeMigrationScript.DeploymentParams memory) {
        if (block.chainid != CHAIN_ID) {
            revert BridgeMigrationScript.BridgeMigrationScript__WrongNetwork(CHAIN_ID, block.chainid);
        }
        return
            BridgeMigrationScript.DeploymentParams({
                chainId: CHAIN_ID,
                bridgedZkToken: BridgedStandardERC20(BRIDGED_ZK_TOKEN),
                beacon: UpgradeableBeacon(SHARED_BEACON),
                expectedImplementation: EXPECTED_IMPLEMENTATION,
                l1ZkToken: IL1ZkToken(vm.envAddress(string.concat(NETWORK_PREFIX, "_L1_ZK_TOKEN"))),
                minterRoleAdmin: vm.envAddress(string.concat(NETWORK_PREFIX, "_MINTER_ROLE_ADMIN"))
            });
    }
}
