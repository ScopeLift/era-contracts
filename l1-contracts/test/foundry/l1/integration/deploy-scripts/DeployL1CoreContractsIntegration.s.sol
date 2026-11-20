// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

// solhint-disable no-console, gas-custom-errors

import {Script} from "forge-std/Script.sol";
import {stdToml} from "forge-std/StdToml.sol";

import {DeployL1CoreContractsScript} from "deploy-scripts/ecosystem/DeployL1CoreContracts.s.sol";
import {Config, CoreDeployedAddresses} from "deploy-scripts/ecosystem/DeployL1CoreUtils.s.sol";

contract DeployL1CoreContractsIntegrationScript is Script, DeployL1CoreContractsScript {
    using stdToml for string;

    function deployEcosystem(Config memory _config) external returns (CoreDeployedAddresses memory) {
        config = _config;
        _deployCoreContracts(false);
        return coreAddresses;
    }

    function test() internal virtual override {}
}
