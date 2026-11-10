// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {L1ZkTokenFixture} from "test/fixtures/L1ZkTokenFixture.sol";

abstract contract L1ZkTokenDeploymentHelpers is Test, L1ZkTokenFixture {
    function _deployL1ZkTokenBytecodeFixture() internal returns (IL1ZkToken _token) {
        (_token, ) = _deployL1ZkTokenFixture();
    }
}
