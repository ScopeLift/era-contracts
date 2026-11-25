// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script} from "forge-std/Script.sol";

abstract contract BridgeMigrationNetworkConfig is Script {
    struct NetworkConfig {
        uint256 chainId;
        string networkPrefix;
        address bridgedZkToken;
        address beacon;
        address expectedImplementation;
    }

    function _getNetworkConfig() internal pure virtual returns (NetworkConfig memory);
}
