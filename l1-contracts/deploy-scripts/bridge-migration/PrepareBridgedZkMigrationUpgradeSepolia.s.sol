// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {PrepareBridgedZkMigrationUpgrade} from "./PrepareBridgedZkMigrationUpgrade.s.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";

contract PrepareBridgedZkMigrationUpgradeSepolia is PrepareBridgedZkMigrationUpgrade {
    function run() public override {
        PrepareBridgedZkMigrationUpgrade.run();
    }

    function _getDeploymentParams() internal view override returns (DeploymentParams memory) {
        return
            DeploymentParams({
                chainId: 11_155_111,
                bridgedZkToken: BridgedStandardERC20(0x2569600E58850a0AaD61F7Dd2569516C3d909521),
                beacon: UpgradeableBeacon(0xdc02065eFB949dd1a05b999E20aC005FA45D38aF),
                expectedImplementation: 0x0C292f401c5dD61349FBd5729A5FDfDcd11D5648,
                l1ZkToken: IL1ZkToken(vm.envAddress("SEPOLIA_L1_ZK_TOKEN")),
                minterRoleAdmin: vm.envAddress("SEPOLIA_MINTER_ROLE_ADMIN")
            });
    }

    function _getImplementation() internal view override returns (BridgedStandardErc20V2) {
        return BridgedStandardErc20V2(vm.envAddress("SEPOLIA_BRIDGE_MIGRATION_IMPLEMENTATION"));
    }
}
