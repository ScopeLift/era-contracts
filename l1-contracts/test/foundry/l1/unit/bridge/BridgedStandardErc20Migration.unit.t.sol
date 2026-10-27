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

    UpgradeableBeacon internal beacon;
    BridgedStandardErc20Migration internal token;
    BridgedStandardErc20Migration internal otherToken;
    IL1ZkToken internal governanceToken;

    function setUp() public virtual {
        beacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        bytes memory _data = DataEncoding.encodeTokenData(
            block.chainid,
            abi.encode("ZK"),
            abi.encode("ZK"),
            abi.encode(uint8(18))
        );
        token = BridgedStandardErc20Migration(address(new BeaconProxy(address(beacon), "")));
        otherToken = BridgedStandardErc20Migration(address(new BeaconProxy(address(beacon), "")));
        // Metadata decoding calls back into the proxy, so initialize after proxy construction.
        token.bridgeInitialize(bytes32(uint256(1)), address(0x5678), _data);
        otherToken.bridgeInitialize(bytes32(uint256(2)), address(0x6789), _data);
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
    }

    function _assumeNonZeroTokenAccount(address _account) internal pure {
        vm.assume(_account != address(0));
    }

    function _upgradeBeaconToMigrationImplementation() internal {
        beacon.upgradeTo(address(new BridgedStandardErc20Migration(address(token), governanceToken)));
    }
}

contract Constructor is BridgedStandardErc20MigrationTest {
    function testFuzz_PreservesTheLegacyBalanceAcrossTheUpgrade(address _holder, uint256 _balance) public {
        _assumeNonZeroTokenAccount(_holder);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToMigrationImplementation();
        assertEq(token.balanceOf(_holder), _balance);
    }

    function testFuzz_PreservesTheLegacyAllowanceAcrossTheUpgrade(
        address _holder,
        address _spender,
        uint256 _allowance
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _assumeNonZeroTokenAccount(_spender);
        vm.prank(_holder);
        token.approve(_spender, _allowance);
        _upgradeBeaconToMigrationImplementation();
        assertEq(token.allowance(_holder, _spender), _allowance);
    }

    function testFuzz_ConfiguresTheBridgedZkProxy(address _bridgedZkToken) public {
        _assumeNonZeroTokenAccount(_bridgedZkToken);
        vm.assume(_bridgedZkToken != address(governanceToken));
        BridgedStandardErc20Migration _implementation = new BridgedStandardErc20Migration(
            _bridgedZkToken,
            governanceToken
        );
        assertEq(_implementation.BRIDGED_ZK_TOKEN(), _bridgedZkToken);
    }

    function testFuzz_ConfiguresTheL1GovernanceToken(address _governanceToken) public {
        // Etch only unused addresses outside the reserved precompile range.
        _governanceToken = address(uint160(_bound(uint160(_governanceToken), 0x10000, type(uint160).max)));
        vm.assume(_governanceToken != address(vm));
        vm.assume(_governanceToken.code.length == 0);
        vm.etch(_governanceToken, address(governanceToken).code);
        BridgedStandardErc20Migration _implementation = new BridgedStandardErc20Migration(
            address(token),
            IL1ZkToken(_governanceToken)
        );
        assertEq(address(_implementation.L1_ZK_TOKEN()), _governanceToken);
    }

    function test_RevertIf_TheBridgedZkProxyIsZero() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidBridgedZkToken.selector);
        new BridgedStandardErc20Migration(address(0), governanceToken);
    }

    function test_RevertIf_TheGovernanceTokenIsZero() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidL1ZkToken.selector);
        new BridgedStandardErc20Migration(address(token), IL1ZkToken(address(0)));
    }

    function testFuzz_RevertIf_TheGovernanceTokenHasNoCode(address _governanceToken) public {
        _assumeNonZeroTokenAccount(_governanceToken);
        vm.assume(_governanceToken.code.length == 0);
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidL1ZkToken.selector);
        new BridgedStandardErc20Migration(address(token), IL1ZkToken(_governanceToken));
    }

    function test_RevertIf_TheGovernanceTokenIsTheLegacyProxy() public {
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__InvalidL1ZkToken.selector);
        new BridgedStandardErc20Migration(address(token), IL1ZkToken(address(token)));
    }
}

contract MigrateBalance is BridgedStandardErc20MigrationTest {
    // The etched L1ZkToken fixture caps supply at 21 billion tokens.
    uint256 internal constant GOVERNANCE_TOKEN_MAX_SUPPLY = 21_000_000_000 ether;

    function setUp() public override {
        super.setUp();
        _upgradeBeaconToMigrationImplementation();
    }

    function testFuzz_BurnsTheRequestedLegacyBalance(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(token.balanceOf(_holder), _balance - _amount);
    }

    function testFuzz_ReducesLegacyTotalSupplyByTheMigratedAmount(
        address _holder,
        uint256 _balance,
        uint256 _otherBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        address _otherHolder = makeAddr("Other holder");
        vm.assume(_holder != _otherHolder);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _otherBalance = _bound(_otherBalance, 0, type(uint256).max - _balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        token.bridgeMint(_otherHolder, _otherBalance);
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(token.totalSupply(), _balance + _otherBalance - _amount);
    }

    function testFuzz_IncreasesTheCallersGovernanceBalanceByTheMigratedAmount(
        address _holder,
        uint256 _balance,
        uint256 _governanceBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _governanceBalance = _boundToRemainingGovernanceTokenSupply(_governanceBalance);
        _mintGovernanceTokensToAccount(_holder, _governanceBalance);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(governanceToken.balanceOf(_holder), _governanceBalance + _amount);
    }

    function testFuzz_IncreasesGovernanceTotalSupplyByTheMigratedAmount(
        address _holder,
        uint256 _balance,
        uint256 _governanceSupply,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _governanceSupply = _boundToRemainingGovernanceTokenSupply(_governanceSupply);
        _mintGovernanceTokensToAccount(makeAddr("Existing governance holder"), _governanceSupply);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(governanceToken.totalSupply(), _governanceSupply + _amount);
    }

    function testFuzz_MigratesTheCallersEntireLegacyBalance(address _holder, uint256 _balance) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        token.bridgeMint(_holder, _balance);
        vm.prank(_holder);
        token.migrateBalance(_balance);
        assertEq(token.balanceOf(_holder), 0);
    }

    function testFuzz_AccumulatesGovernanceTokensAcrossRepeatedMigrations(
        address _holder,
        uint256 _balance,
        uint256 _firstAmount,
        uint256 _secondAmount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 2, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _firstAmount = _bound(_firstAmount, 1, _balance - 1);
        _secondAmount = _bound(_secondAmount, 1, _balance - _firstAmount);
        token.bridgeMint(_holder, _balance);
        vm.startPrank(_holder);
        token.migrateBalance(_firstAmount);
        token.migrateBalance(_secondAmount);
        vm.stopPrank();
        assertEq(governanceToken.balanceOf(_holder), _firstAmount + _secondAmount);
    }

    function testFuzz_EmitsABalanceMigratedEvent(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        vm.expectEmit(true, false, false, true, address(token));
        emit BalanceMigrated(_holder, _amount);
        vm.prank(_holder);
        token.migrateBalance(_amount);
    }

    function test_EmitsABalanceMigratedEventForAZeroAmount() public {
        address _holder = makeAddr("Holder without legacy tokens");
        vm.expectEmit(true, false, false, true, address(token));
        emit BalanceMigrated(_holder, 0);
        vm.prank(_holder);
        token.migrateBalance(0);
    }

    function testFuzz_RevertIf_TheCallerHasInsufficientLegacyBalance(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 0, type(uint256).max - 1);
        _amount = _bound(_amount, _balance + 1, type(uint256).max);
        token.bridgeMint(_holder, _balance);
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(_holder);
        token.migrateBalance(_amount);
    }

    function testFuzz_RevertIf_TheProxyIsNotBridgedZk(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        otherToken.bridgeMint(_holder, _amount);
        vm.expectRevert(BridgedStandardErc20Migration.BridgedStandardErc20Migration__NotBridgedZkToken.selector);
        vm.prank(_holder);
        otherToken.migrateBalance(_amount);
    }

    function testFuzz_RevertIf_TheGovernanceMintFails(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        vm.prank(_holder);
        token.migrateBalance(_amount);
    }

    function testFuzz_PreservesTheLegacyBalanceWhenGovernanceMintingFails(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(token.balanceOf(_holder), _balance);
    }

    function testFuzz_PreservesLegacyTotalSupplyWhenGovernanceMintingFails(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(token.totalSupply(), _balance);
    }

    function _boundToRemainingGovernanceTokenSupply(uint256 _amount) internal view returns (uint256) {
        return _bound(_amount, 0, GOVERNANCE_TOKEN_MAX_SUPPLY - governanceToken.totalSupply());
    }

    function _governanceMintUnauthorizedError() internal view returns (bytes memory) {
        return
            abi.encodePacked(
                "AccessControl: account ",
                Strings.toHexString(uint160(address(token)), 20),
                " is missing role ",
                Strings.toHexString(uint256(governanceToken.MINTER_ROLE()), 32)
            );
    }

    function _mintGovernanceTokensToAccount(address _account, uint256 _amount) internal {
        vm.prank(address(token));
        governanceToken.mint(_account, _amount);
    }
}
