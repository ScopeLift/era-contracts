// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script} from "forge-std/Script.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgeMigrationScript} from "./BridgeMigrationScript.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {MAINNET_CHAIN_ID} from "contracts/common/Config.sol";

abstract contract BridgeMigrationMainnet is Script {
    uint256 internal constant CHAIN_ID = MAINNET_CHAIN_ID;
    string internal constant NETWORK_PREFIX = "MAINNET";
    address internal constant BRIDGED_ZK_TOKEN = 0x66A5cFB2e9c529f14FE6364Ad1075dF3a649C0A5;
    address internal constant SHARED_BEACON = 0xb3618AbcbA795588C43eA602dD0Cd6E952A85a6A;
    address internal constant EXPECTED_IMPLEMENTATION = 0xEA3c8d61A4B5476310975C13964a6Da6eF1dED49;

    function _getMainnetDeploymentParams() internal view returns (BridgeMigrationScript.DeploymentParams memory) {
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
