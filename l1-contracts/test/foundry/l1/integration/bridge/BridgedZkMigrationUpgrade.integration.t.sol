// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol";
import {ProxyAdmin} from "@openzeppelin/contracts-v4/proxy/transparent/ProxyAdmin.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts-v4/proxy/transparent/TransparentUpgradeableProxy.sol";
import {L1ZkTokenFixture} from "test/fixtures/L1ZkTokenFixture.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";
import {BridgeMigrationScript} from "deploy-scripts/bridge-migration/BridgeMigrationScript.sol";
import {BridgeMigrationMainnet} from "deploy-scripts/bridge-migration/BridgeMigrationMainnet.sol";
import {BridgeMigrationSepolia} from "deploy-scripts/bridge-migration/BridgeMigrationSepolia.sol";
import {DeployBridgedZkMigration} from "deploy-scripts/bridge-migration/DeployBridgedZkMigration.s.sol";
import {DeployBridgedZkMigrationMainnet} from "deploy-scripts/bridge-migration/DeployBridgedZkMigrationMainnet.s.sol";
import {DeployBridgedZkMigrationSepolia} from "deploy-scripts/bridge-migration/DeployBridgedZkMigrationSepolia.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldata} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldata.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldataMainnet} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldataMainnet.s.sol";
import {GenerateBridgedZkMigrationUpgradeCalldataSepolia} from "deploy-scripts/bridge-migration/GenerateBridgedZkMigrationUpgradeCalldataSepolia.s.sol";

// Test-only creation code installs the checked-in runtime as an ordinary CREATE deployment.
// This does not exercise the token's original constructor; replace it with the actual L1ZkToken
// implementation deployment when that source is available to this project.
contract L1ZkTokenRuntimeDeployment {
    constructor(bytes memory _runtime) {
        assembly ("memory-safe") {
            return(add(_runtime, 0x20), mload(_runtime))
        }
    }
}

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

        vm.prank(holder);
        system.bridgedToken.migrateBalance(_firstAmount);

        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE - _firstAmount);
        assertEq(system.governanceToken.balanceOf(holder), _firstAmount);
        assertEq(system.bridgedToken.totalSupply() + system.governanceToken.totalSupply(), _combinedSupply);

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

    function test_AnotherProxyOnTheSharedBeaconKeepsItsLegacyBridgeBehavior() public {
        BridgedStandardErc20V2 _otherToken = _deployAnotherProxyOnTheLiveBeacon();
        _otherToken.bridgeMint(holder, HOLDER_BALANCE);

        _grantMintingPermissionThenUpgradeBeacon();

        assertEq(_otherToken.balanceOf(holder), HOLDER_BALANCE);
        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(holder);
        _otherToken.migrateBalance(HOLDER_BALANCE);

        _otherToken.bridgeMint(holder, HOLDER_BALANCE);
        _otherToken.bridgeBurn(holder, HOLDER_BALANCE / 2);

        assertEq(_otherToken.balanceOf(holder), (HOLDER_BALANCE * 3) / 2);
        assertEq(_otherToken.totalSupply(), (HOLDER_BALANCE * 3) / 2);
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

    function test_RevertIf_OnlyAnotherAccountCanGrantMintingPermission() public {
        bytes32 _adminRole = system.upgrade.roleGrantAdminRole();
        address _admin = system.upgrade.roleGrantSender();
        system.governanceToken.grantRole(_adminRole, makeAddr("another minter role admin"));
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
        _expectCalldataGenerationToRevert(
            address(_wrongImplementation),
            "BridgeMigrationScript: implementation immutables do not match this deployment; use the correct address"
        );

        // A proxy forwards both expected getters but cannot safely be a beacon implementation:
        // delegatecall would read its implementation slot from each bridged token's storage.
        ERC1967Proxy _forwardingProxy = new ERC1967Proxy(address(system.implementation), "");
        _expectCalldataGenerationToRevert(
            address(_forwardingProxy),
            "GenerateBridgedZkMigrationUpgradeCalldata: implementation bytecode does not match this build; "
            "use the direct implementation deployed with this checkout and compiler settings"
        );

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

    function _validateForkChainId(uint256 _expectedChainId, string memory _networkPrefix) internal view {
        if (block.chainid != _expectedChainId) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: expected chain ID ",
                    vm.toString(_expectedChainId),
                    " but fork returned ",
                    vm.toString(block.chainid),
                    "; check ",
                    _networkPrefix,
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
        address _bridgedToken,
        address _beacon,
        string memory _networkPrefix
    ) internal returns (SystemUnderTest memory) {
        _validateForkDependency(_bridgedToken, "bridged ZK proxy", _networkPrefix);
        _validateForkDependency(_beacon, "shared beacon", _networkPrefix);
        IL1ZkToken _governanceToken = _deployL1ZkTokenBytecodeFixture();
        address _previousImplementation = UpgradeableBeacon(_beacon).implementation();
        // Each fork suite owns different environment keys, so parallel network setup cannot race.
        vm.setEnv(string.concat(_networkPrefix, "_L1_ZK_TOKEN"), vm.toString(address(_governanceToken)));
        vm.setEnv(string.concat(_networkPrefix, "_MINTER_ROLE_ADMIN"), vm.toString(address(this)));
        _deployment.disableLogging();
        _deployment.run();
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

    function _deployL1ZkTokenBytecodeFixture() internal returns (IL1ZkToken) {
        // Replace this helper with the actual L1ZkToken deployment script once its source is integrated.
        // For an already-deployed token, return its address and use its real role administrator in the grant helper.
        bytes memory _runtime = vm.parseBytes(L1_ZK_TOKEN_RUNTIME);
        if (_runtime.length == 0) {
            revert(
                "BridgedZkMigrationUpgradeTest: L1ZkToken runtime fixture is empty; regenerate the checked-in fixture"
            );
        }

        address _implementation = address(new L1ZkTokenRuntimeDeployment(_runtime));
        ProxyAdmin _proxyAdmin = new ProxyAdmin();
        TransparentUpgradeableProxy _proxy = new TransparentUpgradeableProxy(
            _implementation,
            address(_proxyAdmin),
            abi.encodeCall(IL1ZkToken.initialize, (address(this), address(this), 0))
        );
        return IL1ZkToken(address(_proxy));
    }

    function _fundLegacyHolderAndApproveSpender() internal {
        vm.prank(system.bridgedToken.nativeTokenVault());
        system.bridgedToken.bridgeMint(holder, HOLDER_BALANCE);
        vm.prank(holder);
        system.bridgedToken.approve(spender, HOLDER_ALLOWANCE);
    }

    function _expectCalldataGenerationToRevert(address _implementation, string memory _reason) internal {
        vm.expectRevert(bytes(_reason));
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
        vm.prank(system.upgrade.beaconOwner());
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

contract BridgedZkMigrationUpgradeMainnetScript is BridgedZkMigrationUpgradeTest, BridgeMigrationMainnet {
    uint256 internal constant FORK_BLOCK = 26_280_000;

    function _setUpNetwork() internal override {
        vm.createSelectFork("mainnet", FORK_BLOCK);
        _validateForkChainId(CHAIN_ID, NETWORK_PREFIX);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new DeployBridgedZkMigrationMainnet(),
                new GenerateBridgedZkMigrationUpgradeCalldataMainnet(),
                BRIDGED_ZK_TOKEN,
                SHARED_BEACON,
                NETWORK_PREFIX
            );
    }
}

contract BridgedZkMigrationUpgradeSepoliaScript is BridgedZkMigrationUpgradeTest, BridgeMigrationSepolia {
    uint256 internal constant FORK_BLOCK = 12_005_100;

    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", FORK_BLOCK);
        _validateForkChainId(CHAIN_ID, NETWORK_PREFIX);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new DeployBridgedZkMigrationSepolia(),
                new GenerateBridgedZkMigrationUpgradeCalldataSepolia(),
                BRIDGED_ZK_TOKEN,
                SHARED_BEACON,
                NETWORK_PREFIX
            );
    }
}
