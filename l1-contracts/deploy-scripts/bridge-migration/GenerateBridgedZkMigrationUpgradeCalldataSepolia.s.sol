// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GenerateBridgedZkMigrationUpgradeCalldata} from "./GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {BridgeMigrationSepoliaConfig} from "./BridgeMigrationSepolia.s.sol";

contract GenerateBridgedZkMigrationUpgradeCalldataSepolia is
    GenerateBridgedZkMigrationUpgradeCalldata,
    BridgeMigrationSepoliaConfig
{}
