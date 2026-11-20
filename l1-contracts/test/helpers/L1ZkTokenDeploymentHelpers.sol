// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {ERC1967_BEACON_SLOT} from "contracts/common/Config.sol";
import {L1ZkTokenFixture} from "test/fixtures/L1ZkTokenFixture.sol";

// Shared helpers for tests that use the L1 governance-token fixture.
abstract contract L1ZkTokenDeploymentHelpers is Test, L1ZkTokenFixture {
    function _readProxyBeacon(address _proxy) internal view returns (address) {
        return address(uint160(uint256(vm.load(_proxy, ERC1967_BEACON_SLOT))));
    }

    function _accessControlMissingRoleError(address _account, bytes32 _role) internal pure returns (bytes memory) {
        return
            abi.encodePacked(
                "AccessControl: account ",
                Strings.toHexString(uint160(_account), 20),
                " is missing role ",
                Strings.toHexString(uint256(_role), 32)
            );
    }
}
