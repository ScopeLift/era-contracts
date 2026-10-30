// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {IERC20Metadata} from "@openzeppelin/contracts-v4/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC20Upgradeable} from "@openzeppelin/contracts-upgradeable-v4/token/ERC20/IERC20Upgradeable.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IBridgedStandardToken} from "contracts/bridge/interfaces/IBridgedStandardToken.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";
import {Unauthorized} from "contracts/common/L1ContractErrors.sol";
import {L1ZkTokenFixture} from "../../../../fixtures/L1ZkTokenFixture.sol";

contract BridgedStandardErc20V2Test is Test, L1ZkTokenFixture {
    // The etched L1ZkToken fixture caps supply at 21 billion tokens.
    uint256 internal constant GOVERNANCE_TOKEN_MAX_SUPPLY = 21_000_000_000 ether;

    UpgradeableBeacon internal beacon;
    BridgedStandardErc20V2 internal token;
    BridgedStandardErc20V2 internal otherToken;
    IL1ZkToken internal governanceToken;

    function setUp() public virtual {
        beacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        bytes memory _data = DataEncoding.encodeTokenData(
            block.chainid,
            abi.encode("ZK"),
            abi.encode("ZK"),
            abi.encode(uint8(18))
        );
        token = BridgedStandardErc20V2(address(new BeaconProxy(address(beacon), "")));
        otherToken = BridgedStandardErc20V2(address(new BeaconProxy(address(beacon), "")));
        // Metadata decoding calls back into the proxy, so initialize after proxy construction.
        token.bridgeInitialize(bytes32(uint256(1)), address(0x5678), _data);
        otherToken.bridgeInitialize(bytes32(uint256(2)), address(0x6789), _data);
        governanceToken = IL1ZkToken(makeAddr("L1ZkToken"));
        vm.etch(address(governanceToken), vm.parseBytes(L1_ZK_TOKEN_RUNTIME));
        governanceToken.initialize(address(this), address(this), 0);
        governanceToken.grantRole(governanceToken.MINTER_ROLE(), address(token));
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

    function _assumeNonZeroTokenAccount(address _account) internal pure {
        vm.assume(_account != address(0));
    }

    function _upgradeBeaconToV2Implementation() internal {
        beacon.upgradeTo(address(new BridgedStandardErc20V2(address(token), governanceToken)));
    }
}

contract Constructor is BridgedStandardErc20V2Test {
    function testFuzz_PreservesTheLegacyBalanceAcrossTheUpgrade(address _holder, uint256 _balance) public {
        _assumeNonZeroTokenAccount(_holder);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
        assertEq(token.allowance(_holder, _spender), _allowance);
    }

    function testFuzz_ConfiguresTheBridgedZkProxy(bytes32 _salt) public {
        uint8 _decimals = IERC20Metadata(address(governanceToken)).decimals();
        BridgedStandardErc20V2 _legacyToken = _deployLegacyTokenWithEncodedDecimals(abi.encode(_decimals), _salt);
        BridgedStandardErc20V2 _implementation = new BridgedStandardErc20V2(address(_legacyToken), governanceToken);
        assertEq(_implementation.BRIDGED_ZK_TOKEN(), address(_legacyToken));
    }

    function testFuzz_ConfiguresTheL1GovernanceToken(address _governanceToken) public {
        _governanceToken = _etchGovernanceTokenAtUnusedAddress(_governanceToken);
        BridgedStandardErc20V2 _implementation = new BridgedStandardErc20V2(
            address(token),
            IL1ZkToken(_governanceToken)
        );
        assertEq(address(_implementation.L1_ZK_TOKEN()), _governanceToken);
    }

    function testFuzz_DisablesInitializersOnTheImplementation(
        bytes32 _assetId,
        address _originToken,
        uint8 _decimals
    ) public {
        _assumeNonZeroTokenAccount(_originToken);
        BridgedStandardErc20V2 _implementation = new BridgedStandardErc20V2(address(token), governanceToken);
        bytes memory _data = DataEncoding.encodeTokenData(
            block.chainid,
            abi.encode("ZK"),
            abi.encode("ZK"),
            abi.encode(_decimals)
        );
        vm.expectRevert(bytes("Initializable: contract is already initialized"));
        _implementation.bridgeInitialize(_assetId, _originToken, _data);
    }

    function testFuzz_RevertIf_TheBridgedZkProxyIsZero(address _governanceToken) public {
        _governanceToken = _etchGovernanceTokenAtUnusedAddress(_governanceToken);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__InvalidBridgedZkToken.selector);
        new BridgedStandardErc20V2(address(0), IL1ZkToken(_governanceToken));
    }

    function testFuzz_RevertIf_TheBridgedZkProxyHasNoCode(address _bridgedZkToken, address _governanceToken) public {
        _governanceToken = _etchGovernanceTokenAtUnusedAddress(_governanceToken);
        _assumeNonZeroTokenAccount(_bridgedZkToken);
        vm.assume(_bridgedZkToken.code.length == 0);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__InvalidBridgedZkToken.selector);
        new BridgedStandardErc20V2(_bridgedZkToken, IL1ZkToken(_governanceToken));
    }

    function testFuzz_RevertIf_TheGovernanceTokenIsZero(address _bridgedZkToken) public {
        _bridgedZkToken = _etchGovernanceTokenAtUnusedAddress(_bridgedZkToken);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__InvalidL1ZkToken.selector);
        new BridgedStandardErc20V2(_bridgedZkToken, IL1ZkToken(address(0)));
    }

    function testFuzz_RevertIf_TheGovernanceTokenHasNoCode(address _bridgedZkToken, address _governanceToken) public {
        _bridgedZkToken = _etchGovernanceTokenAtUnusedAddress(_bridgedZkToken);
        _assumeNonZeroTokenAccount(_governanceToken);
        vm.assume(_governanceToken.code.length == 0);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__InvalidL1ZkToken.selector);
        new BridgedStandardErc20V2(_bridgedZkToken, IL1ZkToken(_governanceToken));
    }

    function testFuzz_RevertIf_TheGovernanceTokenIsTheLegacyProxy(address _bridgedZkToken) public {
        _bridgedZkToken = _etchGovernanceTokenAtUnusedAddress(_bridgedZkToken);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__InvalidL1ZkToken.selector);
        new BridgedStandardErc20V2(_bridgedZkToken, IL1ZkToken(_bridgedZkToken));
    }

    function testFuzz_RevertIf_TheTokenDecimalsDoNotMatch(
        uint8 _legacyDecimals,
        bytes32 _salt,
        address _governanceToken
    ) public {
        uint8 _governanceDecimals = IERC20Metadata(address(governanceToken)).decimals();
        _legacyDecimals = uint8(_bound(_legacyDecimals, 0, type(uint8).max - 1));
        if (_legacyDecimals >= _governanceDecimals) {
            _legacyDecimals += 1;
        }
        BridgedStandardErc20V2 _legacyToken = _deployLegacyTokenWithEncodedDecimals(abi.encode(_legacyDecimals), _salt);
        _governanceToken = _etchGovernanceTokenAtUnusedAddress(_governanceToken);
        vm.expectRevert(
            abi.encodeWithSelector(
                BridgedStandardErc20V2.BridgedStandardErc20V2__DecimalsMismatch.selector,
                _legacyDecimals,
                _governanceDecimals
            )
        );
        new BridgedStandardErc20V2(address(_legacyToken), IL1ZkToken(_governanceToken));
    }

    function testFuzz_RevertIf_TheLegacyDecimalsCannotBeRead(bytes32 _salt, address _governanceToken) public {
        BridgedStandardErc20V2 _legacyToken = _deployLegacyTokenWithEncodedDecimals("", _salt);
        _governanceToken = _etchGovernanceTokenAtUnusedAddress(_governanceToken);
        vm.expectRevert();
        new BridgedStandardErc20V2(address(_legacyToken), IL1ZkToken(_governanceToken));
    }

    function _etchGovernanceTokenAtUnusedAddress(address _addressSeed) internal returns (address) {
        // Etch only unused addresses outside the reserved precompile range.
        _addressSeed = address(uint160(_bound(uint160(_addressSeed), 0x10000, type(uint160).max)));
        vm.assume(_addressSeed != address(vm));
        vm.assume(_addressSeed.code.length == 0);
        vm.etch(_addressSeed, address(governanceToken).code);
        return _addressSeed;
    }

    function _deployLegacyTokenWithEncodedDecimals(
        bytes memory _encodedDecimals,
        bytes32 _salt
    ) internal returns (BridgedStandardErc20V2) {
        BridgedStandardErc20V2 _legacyToken = BridgedStandardErc20V2(
            address(new BeaconProxy{salt: _salt}(address(beacon), ""))
        );
        bytes memory _data = DataEncoding.encodeTokenData(
            block.chainid,
            abi.encode("ZK"),
            abi.encode("ZK"),
            _encodedDecimals
        );
        _legacyToken.bridgeInitialize(bytes32(uint256(3)), address(0x7890), _data);
        return _legacyToken;
    }
}



contract BridgeBurn is BridgedStandardErc20V2Test {
    function testFuzz_ReducesTheNonZkBalanceAfterTheUpgrade(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _amount = _bound(_amount, 0, _balance);
        otherToken.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeBurn(_holder, _amount);
        assertEq(otherToken.balanceOf(_holder), _balance - _amount);
    }

    function testFuzz_ReducesNonZkTotalSupplyAfterTheUpgrade(
        address _holder,
        uint256 _balance,
        uint256 _otherBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        address _otherHolder = makeAddr("Other non-ZK holder");
        vm.assume(_holder != _otherHolder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _otherBalance = _bound(_otherBalance, 0, type(uint256).max - _balance);
        _amount = _bound(_amount, 0, _balance);
        otherToken.bridgeMint(_holder, _balance);
        otherToken.bridgeMint(_otherHolder, _otherBalance);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeBurn(_holder, _amount);
        assertEq(otherToken.totalSupply(), _balance + _otherBalance - _amount);
    }

    function testFuzz_ReducesTheLegacyZkBalanceAfterTheUpgrade(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        token.bridgeBurn(_holder, _amount);
        assertEq(token.balanceOf(_holder), _balance - _amount);
    }

    function testFuzz_ReducesLegacyZkTotalSupplyAfterTheUpgrade(
        address _holder,
        uint256 _balance,
        uint256 _otherBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        address _otherHolder = makeAddr("Other legacy ZK holder");
        vm.assume(_holder != _otherHolder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _otherBalance = _bound(_otherBalance, 0, type(uint256).max - _balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        token.bridgeMint(_otherHolder, _otherBalance);
        _upgradeBeaconToV2Implementation();
        token.bridgeBurn(_holder, _amount);
        assertEq(token.totalSupply(), _balance + _otherBalance - _amount);
    }

    function testFuzz_PreservesGovernanceSupplyWhenBurningLegacyZkAfterTheUpgrade(
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 1, type(uint256).max);
        token.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        token.bridgeBurn(_holder, _amount);
        assertEq(governanceToken.totalSupply(), 0);
    }

    function testFuzz_EmitsABridgeBurnEventForNonZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        otherToken.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, false, false, true, address(otherToken));
        emit IBridgedStandardToken.BridgeBurn(_holder, _amount);
        otherToken.bridgeBurn(_holder, _amount);
    }

    function testFuzz_EmitsATransferEventForNonZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        otherToken.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, true, false, true, address(otherToken));
        emit IERC20Upgradeable.Transfer(_holder, address(0), _amount);
        otherToken.bridgeBurn(_holder, _amount);
    }

    function testFuzz_EmitsABridgeBurnEventForLegacyZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        token.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, false, false, true, address(token));
        emit IBridgedStandardToken.BridgeBurn(_holder, _amount);
        token.bridgeBurn(_holder, _amount);
    }

    function testFuzz_EmitsATransferEventForLegacyZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        token.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20Upgradeable.Transfer(_holder, address(0), _amount);
        token.bridgeBurn(_holder, _amount);
    }

    function testFuzz_RevertIf_TheNonZkBurnCallerIsNotTheNativeTokenVaultAfterTheUpgrade(
        address _caller,
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        vm.assume(_caller != otherToken.nativeTokenVault());
        otherToken.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, _caller));
        vm.prank(_caller);
        otherToken.bridgeBurn(_holder, _amount);
    }

    function testFuzz_RevertIf_TheLegacyZkBurnCallerIsNotTheNativeTokenVaultAfterTheUpgrade(
        address _caller,
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        vm.assume(_caller != token.nativeTokenVault());
        token.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, _caller));
        vm.prank(_caller);
        token.bridgeBurn(_holder, _amount);
    }
}

contract MigrateBalance is BridgedStandardErc20V2Test {
    function testFuzz_BurnsTheRequestedLegacyBalance(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _boundToRemainingGovernanceTokenSupply(_balance);
        _amount = _bound(_amount, 0, _balance);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(governanceToken.totalSupply(), _governanceSupply + _amount);
    }

    function testFuzz_MigratesTheCallersEntireLegacyBalance(address _holder, uint256 _balance) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(address(token));
        emit BridgedStandardErc20V2.BalanceMigrated(_holder, _amount);
        vm.prank(_holder);
        token.migrateBalance(_amount);
    }

    function test_EmitsABalanceMigratedEventForAZeroAmount() public {
        address _holder = makeAddr("Holder without legacy tokens");
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(address(token));
        emit BridgedStandardErc20V2.BalanceMigrated(_holder, 0);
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
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(_holder);
        token.migrateBalance(_amount);
    }

    function testFuzz_RevertIf_TheProxyIsNotBridgedZk(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        otherToken.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(_holder);
        otherToken.migrateBalance(_amount);
    }

    function testFuzz_RevertIf_TheImplementationIsCalledDirectly(address _caller, uint256 _amount) public {
        _upgradeBeaconToV2Implementation();
        BridgedStandardErc20V2 _implementation = BridgedStandardErc20V2(beacon.implementation());
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(_caller);
        _implementation.migrateBalance(_amount);
    }

    function testFuzz_RevertIf_TheGovernanceMintFails(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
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
        _upgradeBeaconToV2Implementation();
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        vm.prank(_holder);
        token.migrateBalance(_amount);
        assertEq(token.totalSupply(), _balance);
    }
}

contract BridgeBurn is BridgedStandardErc20V2Test {
    function testFuzz_BurnsLegacyZkBalancesAfterTheUpgrade(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        token.bridgeBurn(_holder, _amount);
        assertEq(token.balanceOf(_holder), _balance - _amount);
    }

    function testFuzz_ReducesLegacyZkSupplyAfterTheUpgrade(address _holder, uint256 _balance, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, type(uint256).max);
        _amount = _bound(_amount, 1, _balance);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        token.bridgeBurn(_holder, _amount);
        assertEq(token.totalSupply(), _balance - _amount);
    }

    function testFuzz_RevertIf_TheHolderOnlyHasGovernanceTokensFromABridgeMint(
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _upgradeBeaconToV2Implementation();
        token.bridgeMint(_holder, _amount);
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        token.bridgeBurn(_holder, _amount);
    }

    function testFuzz_RevertIf_TheHolderHasMigratedTheirEntireLegacyBalance(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        token.bridgeMint(_holder, _amount);
        _upgradeBeaconToV2Implementation();
        vm.prank(_holder);
        token.migrateBalance(_amount);
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        token.bridgeBurn(_holder, _amount);
    }
}

contract BridgeMint is BridgedStandardErc20V2Test {
    function testFuzz_IncreasesTheNonZkBalanceAfterTheUpgrade(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 0, type(uint256).max - _balance);
        otherToken.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeMint(_holder, _amount);
        assertEq(otherToken.balanceOf(_holder), _balance + _amount);
    }

    function testFuzz_IncreasesNonZkTotalSupplyAfterTheUpgrade(
        address _holder,
        uint256 _supply,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        address _otherHolder = makeAddr("Existing non-ZK holder");
        vm.assume(_holder != _otherHolder);
        _amount = _bound(_amount, 0, type(uint256).max - _supply);
        otherToken.bridgeMint(_otherHolder, _supply);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeMint(_holder, _amount);
        assertEq(otherToken.totalSupply(), _supply + _amount);
    }

    function testFuzz_PreservesGovernanceSupplyWhenMintingNonZkAfterTheUpgrade(
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 1, type(uint256).max);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeMint(_holder, _amount);
        assertEq(governanceToken.totalSupply(), 0);
    }

    function testFuzz_EmitsABridgeMintEventForNonZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, false, false, true, address(otherToken));
        emit IBridgedStandardToken.BridgeMint(_holder, _amount);
        otherToken.bridgeMint(_holder, _amount);
    }

    function testFuzz_EmitsATransferEventForNonZkAfterTheUpgrade(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(true, true, false, true, address(otherToken));
        emit IERC20Upgradeable.Transfer(address(0), _holder, _amount);
        otherToken.bridgeMint(_holder, _amount);
    }

    function testFuzz_RevertIf_TheNonZkMintCallerIsNotTheNativeTokenVaultAfterTheUpgrade(
        address _caller,
        address _holder,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        vm.assume(_caller != otherToken.nativeTokenVault());
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, _caller));
        vm.prank(_caller);
        otherToken.bridgeMint(_holder, _amount);
    }

    function testFuzz_IncreasesTheRecipientsGovernanceBalanceForZkBridgeMints(
        address _holder,
        uint256 _governanceBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _governanceBalance = _boundToRemainingGovernanceTokenSupply(_governanceBalance);
        _mintGovernanceTokensToAccount(_holder, _governanceBalance);
        _amount = _boundToRemainingGovernanceTokenSupply(_amount);
        _upgradeBeaconToV2Implementation();
        token.bridgeMint(_holder, _amount);
        assertEq(governanceToken.balanceOf(_holder), _governanceBalance + _amount);
    }

    function testFuzz_LeavesLegacySupplyUnchangedForZkBridgeMints(
        address _holder,
        uint256 _legacyBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        token.bridgeMint(_holder, _legacyBalance);
        _amount = _boundToRemainingGovernanceTokenSupply(_amount);
        _upgradeBeaconToV2Implementation();
        token.bridgeMint(_holder, _amount);
        assertEq(token.totalSupply(), _legacyBalance);
    }

    function testFuzz_PreservesLegacyMintingForOtherTokens(
        address _holder,
        uint256 _legacyBalance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        otherToken.bridgeMint(_holder, _legacyBalance);
        _amount = _bound(_amount, 0, type(uint256).max - _legacyBalance);
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeMint(_holder, _amount);
        assertEq(otherToken.balanceOf(_holder), _legacyBalance + _amount);
    }

    function testFuzz_DoesNotMintGovernanceTokensForOtherAssets(
        address _holder,
        uint256 _governanceSupply,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _governanceSupply = _bound(_governanceSupply, 0, GOVERNANCE_TOKEN_MAX_SUPPLY - 1);
        _mintGovernanceTokensToAccount(_holder, _governanceSupply);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY - _governanceSupply);
        governanceToken.grantRole(governanceToken.MINTER_ROLE(), address(otherToken));
        _upgradeBeaconToV2Implementation();
        otherToken.bridgeMint(_holder, _amount);
        assertEq(governanceToken.totalSupply(), _governanceSupply);
    }

    function testFuzz_PreservesTheLegacyBalanceWhenGovernanceMintingFails(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        token.bridgeMint(_holder, _amount);
        assertEq(token.balanceOf(_holder), _balance);
    }

    function testFuzz_PreservesLegacyTotalSupplyWhenGovernanceMintingFails(
        address _holder,
        uint256 _balance,
        uint256 _amount
    ) public {
        _assumeNonZeroTokenAccount(_holder);
        _balance = _bound(_balance, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        token.bridgeMint(_holder, _balance);
        _upgradeBeaconToV2Implementation();
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        vm.expectRevert(_governanceMintUnauthorizedError());
        token.bridgeMint(_holder, _amount);
        assertEq(token.totalSupply(), _balance);
    }

    function testFuzz_EmitsABridgeMintEvent(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _boundToRemainingGovernanceTokenSupply(_amount);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(address(token));
        emit IBridgedStandardToken.BridgeMint(_holder, _amount);
        token.bridgeMint(_holder, _amount);
    }

    function testFuzz_EmitsABridgeMintEventForOtherTokens(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _upgradeBeaconToV2Implementation();
        vm.expectEmit(address(otherToken));
        emit IBridgedStandardToken.BridgeMint(_holder, _amount);
        otherToken.bridgeMint(_holder, _amount);
    }

    function testFuzz_RevertIf_TheCallerIsNotTheVault(address _caller, address _holder, uint256 _amount) public {
        vm.assume(_caller != address(this));
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, _caller));
        vm.prank(_caller);
        token.bridgeMint(_holder, _amount);
    }

    function testFuzz_RevertIf_TheCallerIsNotTheVaultForOtherTokens(
        address _caller,
        address _holder,
        uint256 _amount
    ) public {
        vm.assume(_caller != address(this));
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(abi.encodeWithSelector(Unauthorized.selector, _caller));
        vm.prank(_caller);
        otherToken.bridgeMint(_holder, _amount);
    }

    function testFuzz_RevertIf_TheGovernanceMintFails(address _holder, uint256 _amount) public {
        _assumeNonZeroTokenAccount(_holder);
        _amount = _bound(_amount, 1, GOVERNANCE_TOKEN_MAX_SUPPLY);
        governanceToken.revokeRole(governanceToken.MINTER_ROLE(), address(token));
        _upgradeBeaconToV2Implementation();
        vm.expectRevert(_governanceMintUnauthorizedError());
        token.bridgeMint(_holder, _amount);
    }
}
