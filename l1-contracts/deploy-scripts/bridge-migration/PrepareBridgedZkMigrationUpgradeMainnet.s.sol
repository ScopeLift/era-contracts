// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PrepareBridgedZkMigrationUpgrade} from "./PrepareBridgedZkMigrationUpgrade.s.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";

contract PrepareBridgedZkMigrationUpgradeMainnet is PrepareBridgedZkMigrationUpgrade {
    function run() public override {
        PrepareBridgedZkMigrationUpgrade.run();
    }

    function _getDeploymentParams() internal view override returns (DeploymentParams memory) {
        return
            DeploymentParams({
                chainId: 1,
                bridgedZkToken: BridgedStandardERC20(0x66A5cFB2e9c529f14FE6364Ad1075dF3a649C0A5),
                beacon: UpgradeableBeacon(0xb3618AbcbA795588C43eA602dD0Cd6E952A85a6A),
                expectedImplementation: 0xEA3c8d61A4B5476310975C13964a6Da6eF1dED49,
                l1ZkToken: IL1ZkToken(vm.envAddress("MAINNET_L1_ZK_TOKEN")),
                minterRoleAdmin: vm.envAddress("MAINNET_MINTER_ROLE_ADMIN")
            });
    }

    function _getImplementation() internal view override returns (BridgedStandardErc20V2) {
        return BridgedStandardErc20V2(vm.envAddress("MAINNET_BRIDGE_MIGRATION_IMPLEMENTATION"));
    }
}
