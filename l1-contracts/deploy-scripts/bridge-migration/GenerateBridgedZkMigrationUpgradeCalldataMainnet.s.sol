// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GenerateBridgedZkMigrationUpgradeCalldata} from "./GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {BridgeMigrationMainnetConfig} from "./BridgeMigrationMainnet.s.sol";

contract GenerateBridgedZkMigrationUpgradeCalldataMainnet is
    GenerateBridgedZkMigrationUpgradeCalldata,
    BridgeMigrationMainnetConfig
{}
