// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GenerateBridgedZkMigrationUpgradeCalldata} from "./GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {BridgeMigrationSepolia} from "./BridgeMigrationSepolia.sol";

contract GenerateBridgedZkMigrationUpgradeCalldataSepolia is
    GenerateBridgedZkMigrationUpgradeCalldata,
    BridgeMigrationSepolia
{}
