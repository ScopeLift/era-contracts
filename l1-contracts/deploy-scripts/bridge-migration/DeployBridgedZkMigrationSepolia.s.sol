// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {DeployBridgedZkMigration} from "./DeployBridgedZkMigration.s.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";

contract DeployBridgedZkMigrationSepolia is DeployBridgedZkMigration {
    function run() public override {
        DeployBridgedZkMigration.run();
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
}
