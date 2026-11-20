// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GenerateBridgedZkMigrationUpgradeCalldata} from "./GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {BridgeMigrationMainnet} from "./BridgeMigrationMainnet.sol";

contract GenerateBridgedZkMigrationUpgradeCalldataMainnet is
    GenerateBridgedZkMigrationUpgradeCalldata,
    BridgeMigrationMainnet
{}
