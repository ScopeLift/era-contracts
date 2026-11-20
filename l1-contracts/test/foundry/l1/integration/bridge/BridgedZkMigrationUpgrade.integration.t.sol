// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol";
import {L1ZkTokenDeploymentHelpers} from "test/helpers/L1ZkTokenDeploymentHelpers.sol";
import {EraZkWithdrawalV31ProofFixture} from "test/fixtures/EraZkWithdrawalV31ProofFixture.sol";
import {EraZkWithdrawalSepoliaStageProofFixture as Stage} from "test/fixtures/EraZkWithdrawalSepoliaStageProofFixture.sol";
import {
    DeploySepoliaStageBridgeMigration,
    GenerateSepoliaStageBridgeMigrationCalldata,
    SepoliaStageBridgeMigrationConfig
} from "test/helpers/SepoliaStageBridgeMigrationScripts.sol";
import {IGetters} from "contracts/state-transition/chain-interfaces/IGetters.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IBridgedStandardToken} from "contracts/bridge/interfaces/IBridgedStandardToken.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {L1NativeTokenVault} from "contracts/bridge/ntv/L1NativeTokenVault.sol";
import {L1AssetRouter} from "contracts/bridge/asset-router/L1AssetRouter.sol";
import {IAssetRouterShared} from "contracts/bridge/asset-router/IAssetRouterShared.sol";
import {L1Nullifier} from "contracts/bridge/L1Nullifier.sol";
import {FinalizeL1DepositParams} from "contracts/bridge/interfaces/IL1Nullifier.sol";
import {IBridgehubBase} from "contracts/core/bridgehub/IBridgehubBase.sol";
import {IL1Bridgehub} from "contracts/core/bridgehub/IL1Bridgehub.sol";
import {IMessageVerification} from "contracts/common/interfaces/IMessageVerification.sol";
import {L1MessageRoot} from "contracts/core/message-root/L1MessageRoot.sol";
import {L1AssetTracker} from "contracts/bridge/asset-tracker/L1AssetTracker.sol";
import {SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK} from "contracts/common/Config.sol";
import {L2Message} from "contracts/common/Messaging.sol";
import {L2_TO_L1_LOGS_MERKLE_TREE_DEPTH, SUPPORTED_PROOF_METADATA_VERSION} from "contracts/common/Config.sol";
import {InvalidProof, WithdrawalAlreadyFinalized} from "contracts/common/L1ContractErrors.sol";
import {L2_ASSET_ROUTER_ADDR} from "contracts/common/l2-helpers/L2ContractAddresses.sol";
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

abstract contract BridgedZkMigrationUpgradeTest is L1ZkTokenDeploymentHelpers {
    // Thrown when a pinned fork no longer matches the expected bridge configuration.
    error BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge(bytes32 dependency);
    // Thrown when a withdrawal test cannot establish its starting state.
    error BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();

    struct SystemUnderTest {
        BridgedStandardErc20V2 bridgedToken;
        IL1ZkToken governanceToken;
        UpgradeableBeacon beacon;
        BridgedStandardErc20V2 implementation;
        GenerateBridgedZkMigrationUpgradeCalldata upgrade;
        address previousImplementation;
        string networkPrefix;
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

    struct DeployedBridge {
        L1NativeTokenVault vault;
        L1AssetRouter router;
        L1Nullifier nullifier;
        IL1Bridgehub bridgehub;
        IMessageVerification messageRoot;
        L1AssetTracker tracker;
        uint256 eraChainId;
        bytes32 zkAssetId;
    }

    uint256 internal constant HOLDER_BALANCE = 1_000 ether;
    uint256 internal constant HOLDER_ALLOWANCE = 75 ether;
    // Keep synthetic withdrawals outside the real batches at the fork pins and past the legacy and v31 cutoffs.
    uint256 internal constant SYNTHETIC_WITHDRAWAL_BATCH_NUMBER = type(uint64).max;

    SystemUnderTest internal system;
    DeployedBridge internal deployedBridge;
    address internal eraSender;
    address internal holder;
    address internal spender;
    uint256 internal nextWithdrawalMessageIndex;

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
        deployedBridge = _discoverDeployedBridge();
        _validateRegisteredEraToken(
            deployedBridge,
            system.bridgedToken,
            deployedBridge.zkAssetId,
            system.bridgedToken.originToken()
        );
        eraSender = makeAddr("Era withdrawal sender");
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

    function test_RepeatedLegacyFundingFinalizesDistinctSyntheticWithdrawals() public {
        uint256 _legacyBalance = system.bridgedToken.balanceOf(holder);
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        // The fifth withdrawal also exercises an index outside the old two-sibling proof.
        uint256 _withdrawalCount = 5;
        for (uint256 _index; _index < _withdrawalCount; _index += 1) {
            _fundLegacyHolderAndApproveSpender();
            assertTrue(
                deployedBridge.nullifier.isWithdrawalFinalized(
                    deployedBridge.eraChainId,
                    SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
                    _index
                )
            );
        }
        assertEq(system.bridgedToken.balanceOf(holder), _legacyBalance + _withdrawalCount * HOLDER_BALANCE);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply + _withdrawalCount * HOLDER_BALANCE);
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

    function test_FinalizingAnEraZkWithdrawalMintsGovernanceTokensThroughTheDeployedVault() public {
        _grantMintingPermissionThenUpgradeBeacon();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _legacyBalance = system.bridgedToken.balanceOf(holder);
        uint256 _governanceBalance = system.governanceToken.balanceOf(holder);
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        uint256 _l1TrackerBalance = _readL1TrackerBalance(deployedBridge.zkAssetId);

        uint256 _messageIndex = _finalizeEraWithdrawal(
            deployedBridge.zkAssetId,
            system.bridgedToken.originToken(),
            HOLDER_BALANCE,
            ""
        );

        assertEq(system.bridgedToken.balanceOf(holder), _legacyBalance);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.balanceOf(holder), _governanceBalance + HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply + HOLDER_BALANCE);
        _assertL1TrackerCredit(deployedBridge.zkAssetId, _l1TrackerBalance, HOLDER_BALANCE);
        assertTrue(
            deployedBridge.nullifier.isWithdrawalFinalized(
                deployedBridge.eraChainId,
                SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
                _messageIndex
            )
        );
    }

    function test_FinalizingAnotherEraAssetPreservesItsLegacyTokensAfterTheSharedBeaconUpgrade() public {
        address _originToken = makeAddr("fork Era native non-ZK token");
        bytes32 _assetId = DataEncoding.encodeNTVAssetId(deployedBridge.eraChainId, _originToken);
        bytes memory _metadata = DataEncoding.encodeTokenData(
            deployedBridge.eraChainId,
            abi.encode("Other Era Token"),
            abi.encode("OTHER"),
            abi.encode(uint8(18))
        );
        address _expectedToken = deployedBridge.vault.calculateCreate2TokenAddress(
            deployedBridge.eraChainId,
            _originToken
        );
        if (deployedBridge.vault.tokenAddress(_assetId) != address(0) || _expectedToken.code.length != 0) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();
        }

        // Finalize before the upgrade so the real vault deploys and registers the legacy proxy.
        _finalizeEraWithdrawal(_assetId, _originToken, HOLDER_BALANCE, _metadata);
        BridgedStandardErc20V2 _otherToken = BridgedStandardErc20V2(deployedBridge.vault.tokenAddress(_assetId));
        _validateRegisteredEraToken(deployedBridge, _otherToken, _assetId, _originToken);
        if (address(_otherToken) != _expectedToken || _otherToken.balanceOf(holder) != HOLDER_BALANCE) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();
        }

        _grantMintingPermissionThenUpgradeBeacon();
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        uint256 _governanceBalance = system.governanceToken.balanceOf(holder);
        uint256 _l1TrackerBalance = _readL1TrackerBalance(_assetId);
        uint256 _messageIndex = _finalizeEraWithdrawal(_assetId, _originToken, HOLDER_BALANCE, _metadata);

        assertEq(_otherToken.balanceOf(holder), HOLDER_BALANCE * 2);
        assertEq(_otherToken.totalSupply(), HOLDER_BALANCE * 2);
        assertEq(system.governanceToken.balanceOf(holder), _governanceBalance);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply);
        _assertL1TrackerCredit(_assetId, _l1TrackerBalance, HOLDER_BALANCE);
        assertTrue(
            deployedBridge.nullifier.isWithdrawalFinalized(
                deployedBridge.eraChainId,
                SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
                _messageIndex
            )
        );
        assertFalse(system.governanceToken.hasRole(system.governanceToken.MINTER_ROLE(), address(_otherToken)));

        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(holder);
        _otherToken.migrateBalance(HOLDER_BALANCE);
        assertEq(_otherToken.balanceOf(holder), HOLDER_BALANCE * 2);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply);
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

    function _readL1TrackerBalance(bytes32 _assetId) internal view virtual returns (uint256);

    function _assertL1TrackerCredit(bytes32 _assetId, uint256 _before, uint256 _amount) internal view virtual;

    function _withdrawalProofVerifier() internal view virtual returns (address, bytes4);

    // Resolves and validates the deployed bridge connected to the existing ZK proxy.
    function _discoverDeployedBridge() internal view virtual returns (DeployedBridge memory _bridge) {
        _bridge.vault = L1NativeTokenVault(payable(system.bridgedToken.nativeTokenVault()));
        _validateForkDependency(address(_bridge.vault), "native token vault", system.networkPrefix);
        _bridge.router = L1AssetRouter(address(_bridge.vault.ASSET_ROUTER()));
        _bridge.nullifier = L1Nullifier(payable(address(_bridge.vault.L1_NULLIFIER())));
        _validateForkDependency(address(_bridge.router), "asset router", system.networkPrefix);
        _validateForkDependency(address(_bridge.nullifier), "nullifier", system.networkPrefix);
        _bridge.bridgehub = _bridge.nullifier.BRIDGE_HUB();
        _validateForkDependency(address(_bridge.bridgehub), "Bridgehub", system.networkPrefix);
        _bridge.eraChainId = _withdrawalChainId(_bridge.router);
        _bridge.zkAssetId = DataEncoding.encodeNTVAssetId(_bridge.eraChainId, system.bridgedToken.originToken());

        if (
            address(_bridge.router.nativeTokenVault()) != address(_bridge.vault) ||
            address(_bridge.nullifier.l1NativeTokenVault()) != address(_bridge.vault) ||
            address(_bridge.nullifier.l1AssetRouter()) != address(_bridge.router) ||
            address(_bridge.router.L1_NULLIFIER()) != address(_bridge.nullifier) ||
            address(_bridge.router.BRIDGE_HUB()) != address(_bridge.bridgehub)
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("counterpart wiring");
        }
        if (
            _bridge.eraChainId == 0 ||
            _bridge.eraChainId == block.chainid ||
            _bridge.vault.L1_CHAIN_ID() != block.chainid ||
            _bridge.bridgehub.L1_CHAIN_ID() != block.chainid ||
            address(_bridge.vault.bridgedTokenBeacon()) != address(system.beacon)
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("chain or beacon");
        }
        if (_bridge.vault.paused() || _bridge.router.paused() || _bridge.nullifier.paused()) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("bridge paused");
        }
    }

    // Verifies that an Era-origin proxy is controlled and registered by the deployed vault.
    function _validateRegisteredEraToken(
        DeployedBridge memory _bridge,
        BridgedStandardErc20V2 _token,
        bytes32 _assetId,
        address _originToken
    ) internal view virtual {
        bytes32 _beaconSlot = bytes32(uint256(keccak256("eip1967.proxy.beacon")) - 1);
        if (
            _bridge.vault.tokenAddress(_assetId) != address(_token) ||
            _bridge.vault.assetId(address(_token)) != _assetId ||
            _bridge.vault.originChainId(_assetId) != _bridge.eraChainId ||
            _bridge.router.assetHandlerAddress(_assetId) != address(_bridge.vault) ||
            _token.assetId() != _assetId ||
            _token.nativeTokenVault() != address(_bridge.vault) ||
            _token.originToken() != _originToken ||
            address(uint160(uint256(vm.load(address(_token), _beaconSlot)))) != address(system.beacon)
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("Era token registration");
        }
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
                    "; check the configured address, fork block, and archive RPC for ",
                    _networkPrefix
                )
            );
        }
    }

    // Finalizes through the real deployed nullifier, router, vault and token implementation.
    // Only the exact inclusion query is simulated: MessageRoot on v31, Bridgehub on the older Sepolia pin.
    // On v31, proof parsing and tracker calls are real. The synthetic proof models direct L1 settlement.
    function _finalizeEraWithdrawal(
        bytes32 _assetId,
        address _originToken,
        uint256 _amount,
        bytes memory _metadata
    ) internal returns (uint256 _messageIndex) {
        _messageIndex = nextWithdrawalMessageIndex;
        nextWithdrawalMessageIndex += 1;

        // One metadata word plus a full path of placeholder log siblings.
        bytes32[] memory _proof = new bytes32[](L2_TO_L1_LOGS_MERKLE_TREE_DEPTH);
        // The last two bytes specify no settlement-layer proof and a final proof node.
        _proof[0] = bytes32(
            abi.encodePacked(uint8(SUPPORTED_PROOF_METADATA_VERSION), uint8(_proof.length - 1), hex"0001")
        );
        FinalizeL1DepositParams memory _params = FinalizeL1DepositParams({
            chainId: deployedBridge.eraChainId,
            l2BatchNumber: SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
            l2MessageIndex: _messageIndex,
            l2Sender: L2_ASSET_ROUTER_ADDR,
            l2TxNumberInBatch: 1,
            message: abi.encodePacked(
                IAssetRouterShared.finalizeDeposit.selector,
                deployedBridge.eraChainId,
                _assetId,
                DataEncoding.encodeBridgeMintData({
                    _originalCaller: eraSender,
                    _remoteReceiver: holder,
                    _originToken: _originToken,
                    _amount: _amount,
                    _erc20Metadata: _metadata
                })
            ),
            merkleProof: _proof
        });
        if (
            deployedBridge.nullifier.isWithdrawalFinalized(
                _params.chainId,
                _params.l2BatchNumber,
                _params.l2MessageIndex
            )
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();
        }
        (address _proofVerifier, bytes4 _proofSelector) = _withdrawalProofVerifier();
        bytes memory _proofCall = abi.encodeWithSelector(
            _proofSelector,
            _params.chainId,
            _params.l2BatchNumber,
            _params.l2MessageIndex,
            L2Message({txNumberInBatch: _params.l2TxNumberInBatch, sender: _params.l2Sender, data: _params.message}),
            _params.merkleProof
        );
        vm.mockCall(_proofVerifier, _proofCall, abi.encode(true));
        vm.expectCall(_proofVerifier, _proofCall);
        if (_assetId == deployedBridge.zkAssetId) {
            vm.expectEmit(true, false, false, true, address(system.bridgedToken));
            emit IBridgedStandardToken.BridgeMint(holder, _amount);
        }
        deployedBridge.nullifier.finalizeDeposit(_params);
        vm.clearMockedCalls();
    }

    function _withdrawalChainId(L1AssetRouter _router) internal view virtual returns (uint256) {
        return _router.ERA_CHAIN_ID();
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
                previousImplementation: _previousImplementation,
                networkPrefix: _networkPrefix
            });
    }

    function _fundLegacyHolderAndApproveSpender() internal {
        // Fund through the production withdrawal path so supply and tracker accounting stay aligned.
        _finalizeEraWithdrawal(deployedBridge.zkAssetId, system.bridgedToken.originToken(), HOLDER_BALANCE, "");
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

abstract contract BridgedZkMigrationUpgradeV31Test is BridgedZkMigrationUpgradeTest {
    error BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(string reason);
    error BridgedZkMigrationUpgradeV31Test__MissingLegacyBalance(address holder);

    struct RealWithdrawal {
        FinalizeL1DepositParams params;
        address legacyHolder;
        address recipient;
        uint256 amount;
    }

    struct MigrationWithdrawalState {
        uint256 holderLegacyBalance;
        uint256 recipientLegacyBalance;
        uint256 legacySupply;
        uint256 holderGovernanceBalance;
        uint256 recipientGovernanceBalance;
        uint256 governanceSupply;
        uint256 l1Balance;
        uint256 eraBalance;
    }

    function test_LegacyMigrationPreservesTrackerAccountingForTheNextEraWithdrawal() public {
        _fundLegacyHolderAndApproveSpender();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceBalance = system.governanceToken.balanceOf(holder);
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        uint256 _l1Balance = deployedBridge.tracker.chainBalance(block.chainid, deployedBridge.zkAssetId);
        uint256 _eraBalance = deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId);
        _grantMintingPermissionThenUpgradeBeacon();

        vm.prank(holder);
        system.bridgedToken.migrateBalance(HOLDER_BALANCE);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply - HOLDER_BALANCE);
        assertEq(system.governanceToken.balanceOf(holder), _governanceBalance + HOLDER_BALANCE);
        assertEq(deployedBridge.tracker.chainBalance(block.chainid, deployedBridge.zkAssetId), _l1Balance);
        assertEq(deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId), _eraBalance);

        _finalizeEraWithdrawal(deployedBridge.zkAssetId, system.bridgedToken.originToken(), HOLDER_BALANCE, "");
        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply - HOLDER_BALANCE);
        assertEq(system.governanceToken.balanceOf(holder), _governanceBalance + 2 * HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply + 2 * HOLDER_BALANCE);
        assertEq(
            deployedBridge.tracker.chainBalance(block.chainid, deployedBridge.zkAssetId),
            _l1Balance + HOLDER_BALANCE
        );
        assertEq(
            deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId),
            _eraBalance - HOLDER_BALANCE
        );
    }

    function test_ARealEraWithdrawalPreservesTrackerAccountingAfterLegacyMigration() public {
        RealWithdrawal memory _fixture = _getRealWithdrawalFixture();
        FinalizeL1DepositParams memory _withdrawal = _fixture.params;
        _revertIfRealWithdrawalIsInvalid(_withdrawal);
        MigrationWithdrawalState memory _before = _readMigrationWithdrawalState(_fixture);
        if (_before.holderLegacyBalance == 0) {
            revert BridgedZkMigrationUpgradeV31Test__MissingLegacyBalance(_fixture.legacyHolder);
        }

        // Upgrade through the generated governance calldata, then migrate an existing holder's entire balance.
        // Use actually tracked legacy supply: fabricating a token balance would invalidate the accounting checks.
        _grantMintingPermissionThenUpgradeBeacon();
        vm.prank(_fixture.legacyHolder);
        system.bridgedToken.migrateBalance(_before.holderLegacyBalance);
        _assertMigrationWithdrawalState(_fixture, _before, 0);

        // A corrupted sibling must fail against the deployed MessageRoot without consuming the claim or tracker credit.
        uint256 _lastProofIndex = _withdrawal.merkleProof.length - 1;
        bytes32 _originalProofWord = _withdrawal.merkleProof[_lastProofIndex];
        _withdrawal.merkleProof[_lastProofIndex] = _originalProofWord ^ bytes32(uint256(1));
        _expectRealMessageInclusion(_withdrawal);
        vm.expectRevert(InvalidProof.selector);
        deployedBridge.nullifier.finalizeDeposit(_withdrawal);
        _assertMigrationWithdrawalState(_fixture, _before, 0);

        // The unmodified proof now releases governance tokens through the real nullifier, router, vault, and tracker.
        _withdrawal.merkleProof[_lastProofIndex] = _originalProofWord;
        _expectRealMessageInclusion(_withdrawal);
        deployedBridge.nullifier.finalizeDeposit(_withdrawal);
        _assertMigrationWithdrawalState(_fixture, _before, _fixture.amount);

        vm.expectRevert(WithdrawalAlreadyFinalized.selector);
        deployedBridge.nullifier.finalizeDeposit(_withdrawal);
        _assertMigrationWithdrawalState(_fixture, _before, _fixture.amount);
    }

    function _discoverDeployedBridge() internal view override returns (DeployedBridge memory _bridge) {
        _bridge = super._discoverDeployedBridge();
        _bridge.messageRoot = IMessageVerification(address(_bridge.nullifier.MESSAGE_ROOT()));
        _bridge.tracker = L1AssetTracker(address(_bridge.vault.l1AssetTracker()));
        _validateForkDependency(address(_bridge.messageRoot), "message root", system.networkPrefix);
        _validateForkDependency(address(_bridge.tracker), "asset tracker", system.networkPrefix);
        if (address(_bridge.tracker.NATIVE_TOKEN_VAULT()) != address(_bridge.vault)) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("tracker wiring");
        }
    }

    function _validateRegisteredEraToken(
        DeployedBridge memory _bridge,
        BridgedStandardErc20V2 _token,
        bytes32 _assetId,
        address _originToken
    ) internal view override {
        super._validateRegisteredEraToken(_bridge, _token, _assetId, _originToken);
        if (!_bridge.tracker.isAssetRegistered(_assetId)) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("tracker registration");
        }
    }

    function _readL1TrackerBalance(bytes32 _assetId) internal view override returns (uint256) {
        return deployedBridge.tracker.chainBalance(block.chainid, _assetId);
    }

    function _assertL1TrackerCredit(bytes32 _assetId, uint256 _before, uint256 _amount) internal view override {
        assertEq(_readL1TrackerBalance(_assetId), _before + _amount);
    }

    function _withdrawalProofVerifier() internal view override returns (address, bytes4) {
        return (address(deployedBridge.messageRoot), IMessageVerification.proveL2MessageInclusionShared.selector);
    }

    function _getRealWithdrawalFixture() internal view virtual returns (RealWithdrawal memory);

    function _readMigrationWithdrawalState(
        RealWithdrawal memory _fixture
    ) internal view returns (MigrationWithdrawalState memory) {
        return
            MigrationWithdrawalState({
                holderLegacyBalance: system.bridgedToken.balanceOf(_fixture.legacyHolder),
                recipientLegacyBalance: system.bridgedToken.balanceOf(_fixture.recipient),
                legacySupply: system.bridgedToken.totalSupply(),
                holderGovernanceBalance: system.governanceToken.balanceOf(_fixture.legacyHolder),
                recipientGovernanceBalance: system.governanceToken.balanceOf(_fixture.recipient),
                governanceSupply: system.governanceToken.totalSupply(),
                l1Balance: deployedBridge.tracker.chainBalance(block.chainid, deployedBridge.zkAssetId),
                eraBalance: deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId)
            });
    }

    function _assertMigrationWithdrawalState(
        RealWithdrawal memory _fixture,
        MigrationWithdrawalState memory _before,
        uint256 _withdrawnAmount
    ) internal view {
        assertEq(system.bridgedToken.balanceOf(_fixture.legacyHolder), 0);
        assertEq(system.bridgedToken.balanceOf(_fixture.recipient), _before.recipientLegacyBalance);
        assertEq(system.bridgedToken.totalSupply(), _before.legacySupply - _before.holderLegacyBalance);
        assertEq(
            system.governanceToken.balanceOf(_fixture.legacyHolder),
            _before.holderGovernanceBalance + _before.holderLegacyBalance
        );
        assertEq(
            system.governanceToken.balanceOf(_fixture.recipient),
            _before.recipientGovernanceBalance + _withdrawnAmount
        );
        assertEq(
            system.governanceToken.totalSupply(),
            _before.governanceSupply + _before.holderLegacyBalance + _withdrawnAmount
        );
        assertEq(
            deployedBridge.tracker.chainBalance(block.chainid, deployedBridge.zkAssetId),
            _before.l1Balance + _withdrawnAmount
        );
        assertEq(
            deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId),
            _before.eraBalance - _withdrawnAmount
        );
        assertTrue(deployedBridge.tracker.isAssetRegistered(deployedBridge.zkAssetId));
        FinalizeL1DepositParams memory _withdrawal = _fixture.params;
        assertEq(
            deployedBridge.nullifier.isWithdrawalFinalized(
                _withdrawal.chainId,
                _withdrawal.l2BatchNumber,
                _withdrawal.l2MessageIndex
            ),
            _withdrawnAmount != 0
        );
    }

    // Expecting the call only observes it: no response, proof, root, or claim flag is mocked or overwritten.
    function _expectRealMessageInclusion(FinalizeL1DepositParams memory _withdrawal) internal {
        vm.expectCall(
            address(deployedBridge.messageRoot),
            abi.encodeCall(
                IMessageVerification.proveL2MessageInclusionShared,
                (
                    _withdrawal.chainId,
                    _withdrawal.l2BatchNumber,
                    _withdrawal.l2MessageIndex,
                    L2Message({
                        txNumberInBatch: _withdrawal.l2TxNumberInBatch,
                        sender: _withdrawal.l2Sender,
                        data: _withdrawal.message
                    }),
                    _withdrawal.merkleProof
                )
            )
        );
    }

    function _revertIfRealWithdrawalIsInvalid(FinalizeL1DepositParams memory _withdrawal) internal view {
        if (
            deployedBridge.eraChainId != _withdrawal.chainId ||
            address(deployedBridge.tracker.MESSAGE_ROOT()) != address(deployedBridge.messageRoot)
        ) {
            revert BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(
                "Check the origin chain and tracker wiring"
            );
        }
        if (
            deployedBridge.nullifier.isWithdrawalFinalized(
                _withdrawal.chainId,
                _withdrawal.l2BatchNumber,
                _withdrawal.l2MessageIndex
            )
        ) {
            revert BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(
                "Choose an unclaimed withdrawal at the fork pin"
            );
        }
        if (
            !deployedBridge.messageRoot.proveL2MessageInclusionShared(
                _withdrawal.chainId,
                _withdrawal.l2BatchNumber,
                _withdrawal.l2MessageIndex,
                L2Message({
                    txNumberInBatch: _withdrawal.l2TxNumberInBatch,
                    sender: _withdrawal.l2Sender,
                    data: _withdrawal.message
                }),
                _withdrawal.merkleProof
            )
        ) {
            revert BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(
                "Refresh the withdrawal message and proof together"
            );
        }
    }
}

contract BridgedZkMigrationUpgradeMainnetScript is
    BridgedZkMigrationUpgradeV31Test,
    BridgeMigrationMainnetConfig,
    EraZkWithdrawalV31ProofFixture
{
    function test_RevertIf_AHolderWithOnlyGovernanceZkTriesToBridgeLegacyZkToEra() public {
        _grantMintingPermissionThenUpgradeBeacon();
        _finalizeEraWithdrawal(deployedBridge.zkAssetId, system.bridgedToken.originToken(), HOLDER_BALANCE, "");

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        uint256 _l1Balance = _readL1TrackerBalance(deployedBridge.zkAssetId);
        uint256 _eraBalance = deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId);
        bytes memory _burnData = DataEncoding.encodeBridgeBurnData(
            HOLDER_BALANCE,
            eraSender,
            address(system.bridgedToken)
        );

        // The vault updates tracker accounting before burning through the upgraded proxy.
        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(address(deployedBridge.router));
        deployedBridge.vault.bridgeBurn(deployedBridge.eraChainId, 0, deployedBridge.zkAssetId, holder, _burnData);

        assertEq(system.bridgedToken.balanceOf(holder), 0);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply);
        assertEq(_readL1TrackerBalance(deployedBridge.zkAssetId), _l1Balance);
        assertEq(deployedBridge.tracker.chainBalance(deployedBridge.eraChainId, deployedBridge.zkAssetId), _eraBalance);
    }

    function _getRealWithdrawalFixture() internal view override returns (RealWithdrawal memory) {
        FinalizeL1DepositParams memory _withdrawal = _getRealV31EraZkWithdrawal();
        L1MessageRoot _root = L1MessageRoot(address(deployedBridge.messageRoot));
        if (
            deployedBridge.zkAssetId != V31_WITHDRAWAL_ASSET_ID ||
            _root.v31UpgradeChainBatchNumber(_withdrawal.chainId) != V31_UPGRADE_BATCH_NUMBER ||
            _withdrawal.l2BatchNumber < V31_UPGRADE_BATCH_NUMBER ||
            _root.chainBatchRoots(_withdrawal.chainId, _withdrawal.l2BatchNumber) != V31_WITHDRAWAL_BATCH_ROOT
        ) {
            revert BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(
                "Check the mainnet asset ID, fork pin and post-v31 batch root"
            );
        }
        return RealWithdrawal(_withdrawal, V31_LEGACY_HOLDER, V31_WITHDRAWAL_RECIPIENT, V31_WITHDRAWAL_AMOUNT);
    }

    function _setUpNetwork() internal override {
        vm.createSelectFork("mainnet", V31_REAL_PROOF_FORK_BLOCK);
        NetworkConfig memory _config = _getNetworkConfig();
        _validateForkChainId(_config.chainId, _config.networkPrefix);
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
    // The public Sepolia bridge predates the tracker and verifies withdrawals through Bridgehub.
    function _withdrawalProofVerifier() internal view override returns (address, bytes4) {
        return (address(deployedBridge.bridgehub), IBridgehubBase.proveL2MessageInclusion.selector);
    }

    function _readL1TrackerBalance(bytes32) internal pure override returns (uint256) {
        return 0;
    }

    function _assertL1TrackerCredit(bytes32, uint256, uint256) internal pure override {}

    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK);
        NetworkConfig memory _config = _getNetworkConfig();
        _validateForkChainId(_config.chainId, _config.networkPrefix);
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

contract BridgedZkMigrationUpgradeSepoliaStageScript is
    BridgedZkMigrationUpgradeV31Test,
    SepoliaStageBridgeMigrationConfig
{
    function _getRealWithdrawalFixture() internal view override returns (RealWithdrawal memory) {
        FinalizeL1DepositParams memory _withdrawal = Stage._getWithdrawal();
        L1MessageRoot _root = L1MessageRoot(address(deployedBridge.messageRoot));
        IGetters _chain = IGetters(deployedBridge.bridgehub.getZKChain(_withdrawal.chainId));
        if (
            deployedBridge.zkAssetId != Stage.ASSET_ID ||
            _root.v31UpgradeChainBatchNumber(_withdrawal.chainId) != Stage.V31_UPGRADE_BATCH ||
            _withdrawal.l2BatchNumber >= Stage.V31_UPGRADE_BATCH ||
            _root.chainBatchRoots(_withdrawal.chainId, _withdrawal.l2BatchNumber) != bytes32(0) ||
            _chain.l2LogsRootHash(_withdrawal.l2BatchNumber) != Stage.BATCH_ROOT
        ) {
            revert BridgedZkMigrationUpgradeV31Test__UnexpectedProofFixture(
                "Check the staging asset ID, fork pin and pre-v31 diamond log root"
            );
        }
        return RealWithdrawal(_withdrawal, Stage.LEGACY_HOLDER, Stage.RECIPIENT, Stage.AMOUNT);
    }

    // The staging router's legacy ERA_CHAIN_ID is 270. This token is registered to chain 499.
    function _withdrawalChainId(L1AssetRouter) internal pure override returns (uint256) {
        return Stage.ERA_CHAIN_ID;
    }

    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", Stage.FORK_BLOCK);
        _validateForkChainId(Stage.SEPOLIA_CHAIN_ID, "SEPOLIA");
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new DeploySepoliaStageBridgeMigration(),
                new GenerateSepoliaStageBridgeMigrationCalldata(),
                _getNetworkConfig()
            );
    }
}
