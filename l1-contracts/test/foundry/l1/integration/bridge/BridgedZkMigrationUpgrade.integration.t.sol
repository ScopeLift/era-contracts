// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol";
import {L1ZkTokenFixture} from "test/fixtures/L1ZkTokenFixture.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IBridgedStandardToken} from "contracts/bridge/interfaces/IBridgedStandardToken.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {
    MAINNET_BRIDGED_ZK_MIGRATION_FORK_BLOCK,
    SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK
} from "contracts/common/Config.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";
import {BridgeMigrationNetworkConfig} from "deploy-scripts/bridge-migration/BridgeMigrationNetworkConfig.sol";
import {BridgeMigrationScript} from "deploy-scripts/bridge-migration/BridgeMigrationScript.sol";
import {
    BridgeMigrationMainnet,
    BridgeMigrationMainnetConfig
} from "deploy-scripts/bridge-migration/BridgeMigrationMainnet.s.sol";
import {
    BridgeMigrationSepolia,
    BridgeMigrationSepoliaConfig
} from "deploy-scripts/bridge-migration/BridgeMigrationSepolia.s.sol";
import {DeployBridgedZkMigration} from "deploy-scripts/bridge-migration/DeployBridgedZkMigration.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldata} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldataMainnet} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldataMainnet.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldataSepolia} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldataSepolia.s.sol";

abstract contract BridgedZkMigrationUpgradeTest is Test, L1ZkTokenFixture {
    struct SystemUnderTest {
        BridgedStandardErc20V2 bridgedToken;
        IL1ZkToken governanceToken;
        UpgradeableBeacon beacon;
        BridgedStandardErc20V2 implementation;
        GenerateBridgedZkMigrationUpgradeCalldata upgrade;
        address previousImplementation;
    }

    struct LegacyState {
        string name;
        string symbol;
        uint8 decimals;
        address originToken;
        address nativeTokenVault;
        address l2Bridge;
        bytes32 assetId;
        uint256 totalSupply;
    }

    uint256 internal constant HOLDER_BALANCE = 1_000 ether;
    uint256 internal constant HOLDER_ALLOWANCE = 75 ether;

    SystemUnderTest internal system;
    address internal holder;
    address internal spender;

    function test_GeneratingUpgradeCalldataLeavesTheLiveBeaconAndMintingPermissionsUnchanged() public view {
        assertEq(system.beacon.implementation(), system.previousImplementation);
        assertFalse(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedToken)));
        assertEq(system.implementation.BRIDGED_ZK_TOKEN(), address(system.bridgedToken));
        assertEq(address(system.implementation.L1_ZK_TOKEN()), address(system.governanceToken));
        assertEq(system.upgrade.roleGrantTarget(), address(system.governanceToken));
        assertEq(system.upgrade.beaconUpgradeTarget(), address(system.beacon));
        assertEq(system.upgrade.beaconOwner(), system.beacon.owner());
        assertEq(system.upgrade.implementationCodeHash(), address(system.implementation).codehash);
    }

    function test_GeneratingUpgradeCalldataRecordsAnAuthorizedMinterRoleAdmin() public view {
        assertEq(system.upgrade.roleGrantSender(), address(this));
        assertTrue(
            system.governanceToken.hasRole(system.upgrade.roleGrantAdminRole(), system.upgrade.roleGrantSender())
        );
    }

    function setUp() public virtual {
        _setUpNetwork();
        system = _fetchOrDeploySystem();
        holder = makeAddr("migration holder");
        spender = makeAddr("legacy allowance spender");
    }

    function test_TheScriptedUpgradePreservesExistingHolderAndBridgeState() public {
        _fundLegacyHolderAndApproveSpender();
        LegacyState memory _before = _readLegacyState();

        _grantMintingPermissionThenUpgradeBeacon();

        assertEq(system.beacon.implementation(), address(system.implementation));
        assertTrue(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedToken)));
        assertFalse(
            system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(system.implementation))
        );
        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.bridgedToken.allowance(holder, spender), HOLDER_ALLOWANCE);
        assertEq(system.bridgedToken.name(), _before.name);
        assertEq(system.bridgedToken.symbol(), _before.symbol);
        assertEq(system.bridgedToken.decimals(), _before.decimals);
        assertEq(system.bridgedToken.originToken(), _before.originToken);
        assertEq(system.bridgedToken.nativeTokenVault(), _before.nativeTokenVault);
        assertEq(system.bridgedToken.l2Bridge(), _before.l2Bridge);
        assertEq(system.bridgedToken.assetId(), _before.assetId);
        assertEq(system.bridgedToken.totalSupply(), _before.totalSupply);
        assertEq(system.governanceToken.totalSupply(), 0);
    }

    function testFuzz_AHolderMigratesInTwoStepsWithoutChangingCombinedSupply(uint256 _firstAmount) public {
        _firstAmount = _bound(_firstAmount, 1, HOLDER_BALANCE - 1);
        _fundLegacyHolderAndApproveSpender();
        _grantMintingPermissionThenUpgradeBeacon();
        uint256 _combinedSupply = system.bridgedToken.totalSupply() + system.governanceToken.totalSupply();

        vm.expectEmit(true, false, false, true, address(system.bridgedToken));
        emit BridgedStandardErc20V2.BalanceMigrated(holder, _firstAmount);
        vm.prank(holder);
        system.bridgedToken.migrateBalance(_firstAmount);

        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE - _firstAmount);
        assertEq(system.governanceToken.balanceOf(holder), _firstAmount);
        assertEq(system.bridgedToken.totalSupply() + system.governanceToken.totalSupply(), _combinedSupply);

        vm.expectEmit(true, false, false, true, address(system.bridgedToken));
        emit BridgedStandardErc20V2.BalanceMigrated(holder, HOLDER_BALANCE - _firstAmount);
        vm.prank(holder);
        system.bridgedToken.migrateBalance(HOLDER_BALANCE - _firstAmount);

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.bridgedToken.totalSupply() + system.governanceToken.totalSupply(), _combinedSupply);
        assertEq(system.bridgedToken.allowance(holder, spender), HOLDER_ALLOWANCE);
    }

    function test_ARejectedGovernanceMintPreservesLegacyTokensUntilPermissionIsGranted() public {
        _fundLegacyHolderAndApproveSpender();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        _executeGeneratedBeaconUpgrade();

        // Deliberately omit the first governance action to verify the cross-token rollback.
        bytes32 _minterRole = system.governanceToken.MINTER_ROLE();
        vm.expectRevert(
            abi.encodePacked(
                "AccessControl: account ",
                Strings.toHexString(uint160(address(system.bridgedToken)), 20),
                " is missing role ",
                Strings.toHexString(uint256(_minterRole), 32)
            )
        );
        vm.prank(holder);
        system.bridgedToken.migrateBalance(HOLDER_BALANCE);

        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.totalSupply(), 0);

        _executeGeneratedMinterGrant();
        vm.prank(holder);
        system.bridgedToken.migrateBalance(HOLDER_BALANCE);

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply - HOLDER_BALANCE);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), HOLDER_BALANCE);
    }

    function test_BridgeMintingCreatesGovernanceBalancesThatCannotBeBurnedThroughTheLegacyBridge() public {
        _grantMintingPermissionThenUpgradeBeacon();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        address _nativeTokenVault = system.bridgedToken.nativeTokenVault();

        // Exercise the token boundary used by the real vault; cross-chain message proofs are outside this suite.
        vm.expectEmit(true, false, false, true, address(system.bridgedToken));
        emit IBridgedStandardToken.BridgeMint(holder, HOLDER_BALANCE);
        vm.prank(_nativeTokenVault);
        system.bridgedToken.bridgeMint(holder, HOLDER_BALANCE);

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply + HOLDER_BALANCE);

        // Governance-only holders have no legacy tokens for the unchanged bridge burn to consume.
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(_nativeTokenVault);
        system.bridgedToken.bridgeBurn(holder, HOLDER_BALANCE);

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply + HOLDER_BALANCE);
    }

    function testFuzz_AnotherProxyOnTheSharedBeaconKeepsItsLegacyBridgeBehavior(
        uint256 _mintAmount,
        uint256 _burnAmount
    ) public {
        _mintAmount = _bound(_mintAmount, 0, type(uint256).max - HOLDER_BALANCE);
        uint256 _balanceAfterMint = HOLDER_BALANCE + _mintAmount;
        _burnAmount = _bound(_burnAmount, 0, _balanceAfterMint);

        BridgedStandardErc20V2 _otherToken = _deployAnotherProxyOnTheLiveBeacon();
        _otherToken.bridgeMint(holder, HOLDER_BALANCE);

        _grantMintingPermissionThenUpgradeBeacon();

        assertEq(_otherToken.balanceOf(holder), HOLDER_BALANCE);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(holder);
        _otherToken.migrateBalance(HOLDER_BALANCE);

        _otherToken.bridgeMint(holder, _mintAmount);
        assertEq(_otherToken.balanceOf(holder), _balanceAfterMint);
        assertEq(_otherToken.totalSupply(), _balanceAfterMint);

        _otherToken.bridgeBurn(holder, _burnAmount);
        uint256 _balanceAfterBurn = _balanceAfterMint - _burnAmount;
        assertEq(_otherToken.balanceOf(holder), _balanceAfterBurn);
        assertEq(_otherToken.totalSupply(), _balanceAfterBurn);
        assertEq(system.governanceToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.totalSupply(), 0);
        assertFalse(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(_otherToken)));
    }

    function test_RevertIf_UpgradeCalldataGenerationRunsOnTheWrongNetwork() public {
        uint256 _expectedChainId = block.chainid;
        uint256 _actualChainId = _expectedChainId + 1;
        vm.chainId(_actualChainId);
        vm.expectRevert(
            abi.encodeWithSelector(
                BridgeMigrationScript.BridgeMigrationScript__WrongNetwork.selector,
                _expectedChainId,
                _actualChainId
            )
        );
        system.upgrade.run();

        assertEq(system.beacon.implementation(), system.previousImplementation);
        assertFalse(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedToken)));
    }

    function test_RevertIf_TheConfiguredMinterRoleAdminNoLongerHoldsTheRole() public {
        bytes32 _adminRole = system.upgrade.roleGrantAdminRole();
        address _admin = system.upgrade.roleGrantSender();
        system.governanceToken.revokeRole(_adminRole, _admin);

        vm.expectRevert(
            abi.encodeWithSelector(
                BridgeMigrationScript.BridgeMigrationScript__InvalidMinterRoleAdmin.selector,
                _admin,
                _adminRole
            )
        );
        system.upgrade.run();
    }

    function test_RevertIf_TheImplementationDoesNotMatchTheConfiguredMigration() public {
        BridgedStandardErc20V2 _otherToken = _deployAnotherProxyOnTheLiveBeacon();
        BridgedStandardErc20V2 _wrongImplementation = new BridgedStandardErc20V2(
            address(_otherToken),
            system.governanceToken
        );
        _expectCalldataGenerationToRejectMismatchedImplementation(address(_wrongImplementation));

        // A proxy forwards both expected getters but cannot safely be a beacon implementation:
        // delegatecall would read its implementation slot from each bridged token's storage.
        ERC1967Proxy _forwardingProxy = new ERC1967Proxy(address(system.implementation), "");
        _expectCalldataGenerationToRejectMismatchedImplementation(address(_forwardingProxy));

        assertEq(system.beacon.implementation(), system.previousImplementation);
        assertFalse(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedToken)));
    }

    function _readLegacyState() internal view returns (LegacyState memory) {
        return
            LegacyState({
                name: system.bridgedToken.name(),
                symbol: system.bridgedToken.symbol(),
                decimals: system.bridgedToken.decimals(),
                originToken: system.bridgedToken.originToken(),
                nativeTokenVault: system.bridgedToken.nativeTokenVault(),
                l2Bridge: system.bridgedToken.l2Bridge(),
                assetId: system.bridgedToken.assetId(),
                totalSupply: system.bridgedToken.totalSupply()
            });
    }

    function _validateForkChainId(BridgeMigrationNetworkConfig.NetworkConfig memory _config) internal view {
        if (block.chainid != _config.chainId) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: expected chain ID ",
                    vm.toString(_config.chainId),
                    " but fork returned ",
                    vm.toString(block.chainid),
                    "; check ",
                    _config.networkPrefix,
                    "_RPC_URL"
                )
            );
        }
    }

    function _validateForkDependency(
        address _dependency,
        string memory _name,
        string memory _networkPrefix
    ) internal view {
        if (_dependency.code.length == 0) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: ",
                    _name,
                    " has no code at ",
                    vm.toString(_dependency),
                    " on fork block ",
                    vm.toString(block.number),
                    "; check the configured address, fork block, and historical state support of ",
                    _networkPrefix,
                    "_RPC_URL"
                )
            );
        }
    }

    function _setUpNetwork() internal virtual;

    function _fetchOrDeploySystem() internal virtual returns (SystemUnderTest memory);

    function _deployAndGenerateUpgradeCalldata(
        DeployBridgedZkMigration _deployment,
        GenerateBridgedZkMigrationUpgradeCalldata _upgrade,
        BridgeMigrationNetworkConfig.NetworkConfig memory _config
    ) internal returns (SystemUnderTest memory) {
        address _bridgedToken = _config.bridgedZkToken;
        address _beacon = _config.beacon;
        string memory _networkPrefix = _config.networkPrefix;
        _validateForkDependency(_bridgedToken, "bridged ZK proxy", _networkPrefix);
        _validateForkDependency(_beacon, "shared beacon", _networkPrefix);
        (IL1ZkToken _governanceToken, ) = _deployL1ZkTokenFixture();
        address _previousImplementation = UpgradeableBeacon(_beacon).implementation();
        // Each fork suite owns different environment keys, so parallel network setup cannot race.
        vm.setEnv(string.concat(_networkPrefix, "_L1_ZK_TOKEN"), vm.toString(address(_governanceToken)));
        _deployment.disableLogging();
        (, , address _deployer) = vm.readCallers();
        address _expectedImplementation = vm.computeCreateAddress(_deployer, vm.getNonce(_deployer));
        _deployment.run();
        assertEq(
            address(_deployment.implementation()),
            _expectedImplementation,
            "CREATE must use the broadcast sender"
        );

        // Calldata generation gets its additional inputs after deployment.
        vm.setEnv(string.concat(_networkPrefix, "_MINTER_ROLE_ADMIN"), vm.toString(address(this)));
        vm.setEnv(
            string.concat(_networkPrefix, "_BRIDGE_MIGRATION_IMPLEMENTATION"),
            vm.toString(address(_deployment.implementation()))
        );
        _upgrade.disableLogging();
        _upgrade.run();

        if (!_governanceToken.hasRole(_upgrade.roleGrantAdminRole(), address(this))) {
            revert(
                "BridgedZkMigrationUpgradeTest: fixture admin cannot grant the minter role; review token initialization"
            );
        }
        return
            SystemUnderTest({
                bridgedToken: BridgedStandardErc20V2(_bridgedToken),
                governanceToken: _governanceToken,
                beacon: UpgradeableBeacon(_beacon),
                implementation: _deployment.implementation(),
                upgrade: _upgrade,
                previousImplementation: _previousImplementation
            });
    }

    function _fundLegacyHolderAndApproveSpender() internal {
        vm.prank(system.bridgedToken.nativeTokenVault());
        system.bridgedToken.bridgeMint(holder, HOLDER_BALANCE);
        vm.prank(holder);
        system.bridgedToken.approve(spender, HOLDER_ALLOWANCE);
    }

    function _expectCalldataGenerationToRejectMismatchedImplementation(address _implementation) internal {
        vm.expectRevert(
            bytes(
                "GenerateBridgedZkMigrationUpgradeCalldata: implementation bytecode does not match this build; "
                "use the direct implementation deployed with this checkout and compiler settings"
            )
        );
        system.upgrade.run(BridgedStandardErc20V2(_implementation));
    }

    function _grantMintingPermissionThenUpgradeBeacon() internal {
        _executeGeneratedMinterGrant();
        _executeGeneratedBeaconUpgrade();
    }

    function _executeGeneratedMinterGrant() internal {
        address _target = system.upgrade.roleGrantTarget();
        bytes memory _calldata = system.upgrade.roleGrantCalldata();
        vm.prank(system.upgrade.roleGrantSender());
        (bool _success, bytes memory _returnData) = _target.call(_calldata);
        if (!_success) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: generated minter grant failed: ",
                    vm.toString(_returnData)
                )
            );
        }
    }

    function _executeGeneratedBeaconUpgrade() internal {
        address _target = system.upgrade.beaconUpgradeTarget();
        bytes memory _calldata = system.upgrade.beaconUpgradeCalldata();
        // Prank only the final authorized caller. ProtocolUpgradeHandler approvals and timelocks are not simulated.
        address _beaconOwner = system.upgrade.beaconOwner();
        vm.expectEmit(true, false, false, false, _target);
        emit UpgradeableBeacon.Upgraded(address(system.implementation));
        vm.prank(_beaconOwner);
        (bool _success, bytes memory _returnData) = _target.call(_calldata);
        if (!_success) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: generated beacon upgrade failed: ",
                    vm.toString(_returnData)
                )
            );
        }
    }

    function _deployAnotherProxyOnTheLiveBeacon() internal returns (BridgedStandardErc20V2) {
        BridgedStandardErc20V2 _otherToken = BridgedStandardErc20V2(
            address(new BeaconProxy(address(system.beacon), ""))
        );
        // Initialize after construction because the live implementation decodes metadata through proxy callbacks.
        _otherToken.bridgeInitialize(
            keccak256("unrelated bridged token"),
            makeAddr("unrelated origin token"),
            DataEncoding.encodeTokenData(
                block.chainid,
                abi.encode("Other Token"),
                abi.encode("OTHER"),
                abi.encode(uint8(18))
            )
        );
        return _otherToken;
    }
}

contract BridgedZkMigrationUpgradeMainnetScript is BridgedZkMigrationUpgradeTest, BridgeMigrationMainnetConfig {
    function _setUpNetwork() internal override {
        vm.createSelectFork("mainnet", MAINNET_BRIDGED_ZK_MIGRATION_FORK_BLOCK);
        _validateForkChainId(_getNetworkConfig());
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new BridgeMigrationMainnet(),
                new GenerateBridgedZkMigrationUpgradeCalldataMainnet(),
                _getNetworkConfig()
            );
    }
}

contract BridgedZkMigrationUpgradeSepoliaScript is BridgedZkMigrationUpgradeTest, BridgeMigrationSepoliaConfig {
    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK);
        _validateForkChainId(_getNetworkConfig());
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new BridgeMigrationSepolia(),
                new GenerateBridgedZkMigrationUpgradeCalldataSepolia(),
                _getNetworkConfig()
            );
    }
}
