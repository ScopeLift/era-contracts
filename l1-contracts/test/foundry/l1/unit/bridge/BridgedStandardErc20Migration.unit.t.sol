// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {BridgedStandardErc20Migration} from "contracts/bridge/BridgedStandardErc20Migration.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";

contract BridgedStandardErc20MigrationTest is Test {
    event BalanceMigrated(address indexed account, uint256 amount);

    error BridgedStandardErc20MigrationTest__EmptyL1ZkTokenRuntime();

    uint256 internal constant INITIAL_BALANCE = 1_000_000 ether;
    address internal holder = address(0x1234);
    BridgedStandardErc20Migration internal token;
    BridgedStandardErc20Migration internal otherToken;
    IL1ZkToken internal governanceToken;

    function setUp() public virtual {
        UpgradeableBeacon _beacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        bytes memory _data = DataEncoding.encodeTokenData(
            block.chainid,
            abi.encode("ZK"),
            abi.encode("ZK"),
            abi.encode(uint8(18))
        );
        token = BridgedStandardErc20Migration(address(new BeaconProxy(address(_beacon), "")));
        otherToken = BridgedStandardErc20Migration(address(new BeaconProxy(address(_beacon), "")));
        // Metadata decoding calls back into the proxy, so initialize after proxy construction.
        token.bridgeInitialize(bytes32(uint256(1)), address(0x5678), _data);
        otherToken.bridgeInitialize(bytes32(uint256(2)), address(0x6789), _data);
        token.bridgeMint(holder, INITIAL_BALANCE);
        otherToken.bridgeMint(holder, INITIAL_BALANCE);
        vm.prank(holder);
        token.approve(address(0x9999), 42);
        string memory _runtimePath = "test/fixtures/L1ZkToken.runtime.hex";
        string memory _runtimeHex = vm.readLine(_runtimePath);
        vm.closeFile(_runtimePath);
        if (bytes(_runtimeHex).length == 0) {
            revert BridgedStandardErc20MigrationTest__EmptyL1ZkTokenRuntime();
        }
        governanceToken = IL1ZkToken(makeAddr("L1ZkToken"));
        vm.etch(address(governanceToken), vm.parseBytes(_runtimeHex));
        governanceToken.initialize(address(this), address(this), 0);
        governanceToken.grantRole(governanceToken.MINTER_ROLE(), address(token));
        _beacon.upgradeTo(address(new BridgedStandardErc20Migration(address(token), governanceToken)));
    }
}

contract Constructor is BridgedStandardErc20MigrationTest {
    function test_PreservesTheLegacyBalanceAcrossTheUpgrade() public view {
        assertEq(token.balanceOf(holder), INITIAL_BALANCE);
    }

    function test_PreservesTheLegacyAllowanceAcrossTheUpgrade() public view {
        assertEq(token.allowance(holder, address(0x9999)), 42);
    }

    function test_ConfiguresTheBridgedZkProxy() public view {
        assertEq(token.BRIDGED_ZK_TOKEN(), address(token));
    }

    function test_ConfiguresTheL1GovernanceToken() public view {
        assertEq(address(token.L1_ZK_TOKEN()), address(governanceToken));
    }

    function test_RevertIf_TheBridgedZkProxyIsZero() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidBridgedZkToken.selector);
        new BridgedStandardErc20Migration(address(0), governanceToken);
    }

    function test_RevertIf_TheGovernanceTokenHasNoCode() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidL1ZkToken.selector);
        new BridgedStandardErc20Migration(address(token), IL1ZkToken(address(0)));
    }

    function test_RevertIf_TheGovernanceTokenIsTheLegacyProxy() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidL1ZkToken.selector);
        new BridgedStandardErc20Migration(address(token), IL1ZkToken(address(token)));
    }
}

contract MigrateBalance is BridgedStandardErc20MigrationTest {
    function testFuzz_BurnsTheRequestedLegacyBalance(uint256 _amount) public {
        _amount = _bound(_amount, 0, INITIAL_BALANCE);
        vm.prank(holder);
        token.migrateBalance(_amount);
        assertEq(token.balanceOf(holder), INITIAL_BALANCE - _amount);
    }

    function testFuzz_ReducesLegacyTotalSupplyByTheMigratedAmount(uint256 _amount) public {
        _amount = _bound(_amount, 0, INITIAL_BALANCE);
        vm.prank(holder);
        token.migrateBalance(_amount);
        assertEq(token.totalSupply(), INITIAL_BALANCE - _amount);
    }

    function testFuzz_MintsAnEqualGovernanceBalanceToTheCaller(uint256 _amount) public {
        _amount = _bound(_amount, 0, INITIAL_BALANCE);
        vm.prank(holder);
        token.migrateBalance(_amount);
        assertEq(governanceToken.balanceOf(holder), _amount);
    }

    function testFuzz_EmitsABalanceMigratedEvent(uint256 _amount) public {
        _amount = _bound(_amount, 0, INITIAL_BALANCE);
        vm.expectEmit(true, false, false, true, address(token));
        emit BalanceMigrated(holder, _amount);
        vm.prank(holder);
        token.migrateBalance(_amount);
    }

    function test_RevertIf_TheCallerHasInsufficientLegacyBalance() public {
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(holder);
        token.migrateBalance(INITIAL_BALANCE + 1);
    }

    function test_RevertIf_TheProxyIsNotBridgedZk() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__NotBridgedZkToken.selector);
        vm.prank(holder);
        otherToken.migrateBalance(1);
    }

    function test_RevertIf_TheGovernanceMintFails() public {
        bytes32 _minterRole = governanceToken.MINTER_ROLE();
        governanceToken.revokeRole(_minterRole, address(token));
        vm.expectRevert(
            abi.encodePacked(
                "AccessControl: account ",
                Strings.toHexString(uint160(address(token)), 20),
                " is missing role ",
                Strings.toHexString(uint256(_minterRole), 32)
            )
        );
        vm.prank(holder);
        token.migrateBalance(INITIAL_BALANCE);
        assertEq(token.balanceOf(holder), INITIAL_BALANCE);
    }
}
