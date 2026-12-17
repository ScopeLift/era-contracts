// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IAccessControl} from "@openzeppelin/contracts-v4/access/IAccessControl.sol";
import {IERC5805} from "@openzeppelin/contracts-v4/interfaces/IERC5805.sol";
import {BeaconProxy} from "@openzeppelin/contracts-v4/proxy/beacon/BeaconProxy.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts-v4/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";
import {L1ZkTokenDeploymentHelpers} from "test/helpers/L1ZkTokenDeploymentHelpers.sol";
import {EraZkWithdrawalV31ProofFixture} from "test/fixtures/EraZkWithdrawalV31ProofFixture.sol";
import {SepoliaStageBridgeMigrationFixture as Stage} from "test/fixtures/SepoliaStageBridgeMigrationFixture.sol";
import {
    MAINNET_RPC_URL_ENV_VAR,
    SEPOLIA_RPC_URL_ENV_VAR,
    WITHDRAWAL_TEST_REPEATED_WITHDRAWAL_COUNT,
    WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT,
    WITHDRAWAL_TEST_SYNTHETIC_TX_NUMBER_IN_BATCH
} from "test/foundry/TestConstants.sol";
import {
    DeploySepoliaStageBridgeMigration,
    GenerateSepoliaStageBridgeMigrationCalldata,
    SepoliaStageBridgeMigrationConfig
} from "test/helpers/SepoliaStageBridgeMigrationScripts.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {IBridgedStandardToken} from "contracts/bridge/interfaces/IBridgedStandardToken.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {L1NativeTokenVault} from "contracts/bridge/ntv/L1NativeTokenVault.sol";
import {L1AssetRouter} from "contracts/bridge/asset-router/L1AssetRouter.sol";
import {IL1AssetRouter} from "contracts/bridge/asset-router/IL1AssetRouter.sol";
import {NEW_ENCODING_VERSION} from "contracts/bridge/asset-router/IAssetRouterBase.sol";
import {IAssetRouterShared} from "contracts/bridge/asset-router/IAssetRouterShared.sol";
import {L1Nullifier} from "contracts/bridge/L1Nullifier.sol";
import {FinalizeL1DepositParams} from "contracts/bridge/interfaces/IL1Nullifier.sol";
import {IL1Bridgehub} from "contracts/core/bridgehub/IL1Bridgehub.sol";
import {L2TransactionRequestTwoBridgesOuter} from "contracts/core/bridgehub/IBridgehubBase.sol";
import {IMessageVerification} from "contracts/common/interfaces/IMessageVerification.sol";
import {L1MessageRoot} from "contracts/core/message-root/L1MessageRoot.sol";
import {L1AssetTracker} from "contracts/bridge/asset-tracker/L1AssetTracker.sol";
import {L2Message, TxStatus} from "contracts/common/Messaging.sol";
import {MessageHashing} from "contracts/common/libraries/MessageHashing.sol";
import {
    L2_L1_LOGS_TREE_DEFAULT_LEAF_HASH,
    L2_TO_L1_LOGS_MERKLE_TREE_DEPTH,
    REQUIRED_L2_GAS_PRICE_PER_PUBDATA,
    SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK,
    SEPOLIA_CHAIN_ID,
    SUPPORTED_PROOF_METADATA_VERSION
} from "contracts/common/Config.sol";
import {DepositDoesNotExist, InvalidProof, WithdrawalAlreadyFinalized} from "contracts/common/L1ContractErrors.sol";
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

abstract contract BridgedZkMigrationScriptTest is L1ZkTokenDeploymentHelpers {
    struct SystemUnderTest {
        BridgedStandardErc20V2 bridgedToken;
        IL1ZkToken governanceToken;
        UpgradeableBeacon beacon;
        BridgedStandardErc20V2 implementation;
        GenerateBridgedZkMigrationUpgradeCalldata upgrade;
        address previousImplementation;
        string rpcUrlEnvVar;
    }

    SystemUnderTest internal system;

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
    }

    function _validateForkChainId(uint256 _expectedChainId, string memory _rpcUrlEnvVar) internal view {
        if (block.chainid != _expectedChainId) {
            revert(
                string.concat(
                    "BridgedZkMigrationUpgradeTest: expected chain ID ",
                    vm.toString(_expectedChainId),
                    " but fork returned ",
                    vm.toString(block.chainid),
                    "; check ",
                    _rpcUrlEnvVar
                )
            );
        }
    }

    function _validateForkDependency(
        address _dependency,
        string memory _name,
        string memory _rpcUrlEnvVar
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
                    "; check the configured address, fork block, and archive RPC in ",
                    _rpcUrlEnvVar
                )
            );
        }
    }

    function _setUpNetwork() internal virtual;

    function _fetchOrDeploySystem() internal virtual returns (SystemUnderTest memory);

    function _deployAndGenerateUpgradeCalldata(
        DeployBridgedZkMigration _deployment,
        GenerateBridgedZkMigrationUpgradeCalldata _upgrade,
        BridgeMigrationNetworkConfig.NetworkConfig memory _config,
        string memory _rpcUrlEnvVar
    ) internal returns (SystemUnderTest memory) {
        string memory _networkPrefix = _config.networkPrefix;
        _validateForkDependency(_config.bridgedZkToken, "bridged ZK proxy", _rpcUrlEnvVar);
        _validateForkDependency(_config.beacon, "shared beacon", _rpcUrlEnvVar);
        (IL1ZkToken _governanceToken, ) = _deployL1ZkTokenFixture();
        address _previousImplementation = UpgradeableBeacon(_config.beacon).implementation();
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
                bridgedToken: BridgedStandardErc20V2(_config.bridgedZkToken),
                governanceToken: _governanceToken,
                beacon: UpgradeableBeacon(_config.beacon),
                implementation: _deployment.implementation(),
                upgrade: _upgrade,
                previousImplementation: _previousImplementation,
                rpcUrlEnvVar: _rpcUrlEnvVar
            });
    }

    function _grantMintingPermissionThenUpgradeBeacon() internal {
        _executeGeneratedMinterGrant();
        _executeGeneratedBeaconUpgrade();
    }

    function _executeGeneratedMinterGrant() internal {
        address _target = system.upgrade.roleGrantTarget();
        bytes memory _calldata = system.upgrade.roleGrantCalldata();
        address _admin = system.upgrade.roleGrantSender();
        bytes32 _minterRole = system.governanceToken.MINTER_ROLE();
        vm.expectEmit(_target);
        emit IAccessControl.RoleGranted(_minterRole, address(system.bridgedToken), _admin);
        vm.prank(_admin);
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
        vm.expectEmit(_target);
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
}

abstract contract BridgedZkMigrationUpgradeTest is BridgedZkMigrationScriptTest {
    // Thrown when a pinned fork no longer matches the expected bridge configuration.
    error BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge(bytes32 dependency);
    // Thrown when a withdrawal test cannot establish its starting state.
    error BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();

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

    struct EraDeposit {
        BridgedStandardErc20V2 token;
        bytes32 assetId;
        uint256 amount;
        bytes assetData;
        bytes32 txHash;
        bytes32 dataHash;
        uint256 batchNumber;
        bytes32[] proof;
        uint256 initialLegacySupply;
        uint256 initialGovernanceSupply;
        uint256 initialL1Balance;
        uint256 initialEraBalance;
    }

    uint256 internal constant HOLDER_BALANCE = 1_000 ether;
    uint256 internal constant HOLDER_ALLOWANCE = 75 ether;
    uint256 internal constant PARTIAL_MIGRATION_AMOUNT = HOLDER_BALANCE / 3;
    // Keep synthetic withdrawals beyond the executed batches at the fork pins and past the v31 upgrade markers.
    uint256 internal constant SYNTHETIC_WITHDRAWAL_BATCH_NUMBER = type(uint64).max;

    DeployedBridge internal deployedBridge;
    address internal eraSender;
    address internal holder;
    address internal spender;
    uint256 internal nextWithdrawalMessageIndex;

    function setUp() public virtual override {
        super.setUp();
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
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceSupply = system.governanceToken.totalSupply();

        _migrateLegacyBalance(_firstAmount);
        _assertMigrationState(_legacySupply, _governanceSupply, _firstAmount);

        _migrateLegacyBalance(HOLDER_BALANCE - _firstAmount);
        _assertMigrationState(_legacySupply, _governanceSupply, HOLDER_BALANCE);
    }

    function test_MigratingAfterDelegationIncreasesCurrentVotesWithoutChangingPastVotes() public {
        _fundLegacyHolderAndApproveSpender();
        _grantMintingPermissionThenUpgradeBeacon();
        IERC5805 _votes = IERC5805(address(system.governanceToken));
        address _delegatee = makeAddr("L1 delegate");

        _migrateLegacyBalance(PARTIAL_MIGRATION_AMOUNT);
        assertEq(_votes.delegates(holder), address(0));
        assertEq(_votes.getVotes(holder), 0);
        assertEq(_votes.getVotes(_delegatee), 0);

        // The token uses timestamps. Give each mint and the delegation a distinct checkpoint.
        uint48 _firstMintTime = _votes.clock();
        vm.warp(_firstMintTime + 1);
        vm.prank(holder);
        _votes.delegate(_delegatee);
        assertEq(_votes.getVotes(_delegatee), PARTIAL_MIGRATION_AMOUNT);

        uint48 _delegationTime = _votes.clock();
        vm.warp(_delegationTime + 1);
        _migrateLegacyBalance(HOLDER_BALANCE - PARTIAL_MIGRATION_AMOUNT);

        assertEq(_votes.delegates(holder), _delegatee);
        assertEq(_votes.getVotes(holder), 0);
        assertEq(_votes.getVotes(_delegatee), HOLDER_BALANCE);
        assertEq(_votes.getPastVotes(_delegatee, _firstMintTime), 0);
        assertEq(_votes.getPastVotes(_delegatee, _delegationTime), PARTIAL_MIGRATION_AMOUNT);
        assertEq(_votes.getPastTotalSupply(_delegationTime), PARTIAL_MIGRATION_AMOUNT);
    }

    function test_RepeatedLegacyFundingFinalizesDistinctSyntheticWithdrawals() public {
        uint256 _legacyBalance = system.bridgedToken.balanceOf(holder);
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        // The fifth withdrawal also exercises an index outside the old two-sibling proof.
        for (uint256 _index; _index < WITHDRAWAL_TEST_REPEATED_WITHDRAWAL_COUNT; _index += 1) {
            _fundLegacyHolderAndApproveSpender();
            assertTrue(
                deployedBridge.nullifier.isWithdrawalFinalized(
                    deployedBridge.eraChainId,
                    SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
                    _index
                )
            );
        }
        uint256 _totalWithdrawn = WITHDRAWAL_TEST_REPEATED_WITHDRAWAL_COUNT * HOLDER_BALANCE;
        assertEq(system.bridgedToken.balanceOf(holder), _legacyBalance + _totalWithdrawn);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply + _totalWithdrawn);
    }

    function test_ARejectedGovernanceMintPreservesLegacyTokensUntilPermissionIsGranted() public {
        _fundLegacyHolderAndApproveSpender();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        _executeGeneratedBeaconUpgrade();

        // Deliberately omit the first governance action to verify the cross-token rollback.
        _expectMigrationToFailWithoutMinterRole(HOLDER_BALANCE);
        _assertMigrationState(_legacySupply, _governanceSupply, 0);

        _executeGeneratedMinterGrant();
        _migrateLegacyBalance(HOLDER_BALANCE);
        _assertMigrationState(_legacySupply, _governanceSupply, HOLDER_BALANCE);
    }

    function test_RevokingTheMinterRoleBetweenMigrationsPreservesBalancesAndVotesUntilRetry() public {
        _fundLegacyHolderAndApproveSpender();
        _grantMintingPermissionThenUpgradeBeacon();
        uint256 _legacySupply = system.bridgedToken.totalSupply();
        uint256 _governanceSupply = system.governanceToken.totalSupply();
        IERC5805 _votes = IERC5805(address(system.governanceToken));

        _migrateLegacyBalance(PARTIAL_MIGRATION_AMOUNT);
        _assertMigrationState(_legacySupply, _governanceSupply, PARTIAL_MIGRATION_AMOUNT);
        vm.prank(holder);
        _votes.delegate(holder);
        assertEq(_votes.getVotes(holder), PARTIAL_MIGRATION_AMOUNT);

        bytes32 _minterRole = system.governanceToken.MINTER_ROLE();
        address _admin = system.upgrade.roleGrantSender();
        vm.expectEmit(address(system.governanceToken));
        emit IAccessControl.RoleRevoked(_minterRole, address(system.bridgedToken), _admin);
        vm.prank(_admin);
        system.governanceToken.revokeRole(_minterRole, address(system.bridgedToken));

        _expectMigrationToFailWithoutMinterRole(HOLDER_BALANCE - PARTIAL_MIGRATION_AMOUNT);
        _assertMigrationState(_legacySupply, _governanceSupply, PARTIAL_MIGRATION_AMOUNT);
        assertEq(_votes.getVotes(holder), PARTIAL_MIGRATION_AMOUNT);

        uint48 _failedMigrationTime = _votes.clock();
        vm.warp(_failedMigrationTime + 1);
        _executeGeneratedMinterGrant();
        _migrateLegacyBalance(HOLDER_BALANCE - PARTIAL_MIGRATION_AMOUNT);
        _assertMigrationState(_legacySupply, _governanceSupply, HOLDER_BALANCE);
        assertEq(_votes.getVotes(holder), HOLDER_BALANCE);
        assertEq(_votes.getPastVotes(holder, _failedMigrationTime), PARTIAL_MIGRATION_AMOUNT);
    }

    function testFuzz_AFailedPreUpgradeZkDepositRefundsGovernanceZkAfterTheUpgrade(uint256 _amount) public {
        _amount = _bound(_amount, 1, HOLDER_BALANCE);
        _fundLegacyZkHolder();
        EraDeposit memory _deposit = _depositToEra(system.bridgedToken, _amount);

        // The beacon implementation at claim time determines which token the depositor receives.
        _grantMintingPermissionThenUpgradeBeacon();
        _recoverGovernanceZk(_deposit);
    }

    function test_AFailedZkDepositAfterTheUpgradeRequiresAValidProofAndPaysOnlyOnce() public {
        _fundLegacyZkHolder();
        _grantMintingPermissionThenUpgradeBeacon();
        EraDeposit memory _deposit = _depositToEra(system.bridgedToken, HOLDER_BALANCE);

        bytes32 _sibling = _deposit.proof[1];
        _deposit.proof[1] = bytes32(uint256(_sibling) ^ 1);
        vm.expectRevert(InvalidProof.selector);
        _claimFailedDeposit(_deposit);
        _assertDepositPending(_deposit);

        _deposit.proof[1] = _sibling;
        _recoverGovernanceZk(_deposit);

        vm.expectRevert(abi.encodeWithSelector(DepositDoesNotExist.selector, bytes32(0), _deposit.dataHash));
        _claimFailedDeposit(_deposit);
    }

    function test_RecoveryCanBeRetriedAfterTheBridgeReceivesMintingPermission() public {
        _fundLegacyZkHolder();
        _executeGeneratedBeaconUpgrade();
        EraDeposit memory _deposit = _depositToEra(system.bridgedToken, PARTIAL_MIGRATION_AMOUNT);

        // A rejected mint must undo both nullifier deletion and the vault's tracker updates.
        vm.expectRevert(
            _accessControlMissingRoleError(address(system.bridgedToken), system.governanceToken.MINTER_ROLE())
        );
        _claimFailedDeposit(_deposit);
        _assertDepositPending(_deposit);

        _executeGeneratedMinterGrant();
        _recoverGovernanceZk(_deposit);
    }

    function test_AFailedDepositOfAnotherEraAssetRefundsItsOriginalBridgedToken() public {
        BridgedStandardErc20V2 _otherToken = _fundLegacyNonZkHolder();
        _grantMintingPermissionThenUpgradeBeacon();
        EraDeposit memory _deposit = _depositToEra(_otherToken, HOLDER_BALANCE);

        _recoverToDepositor(_deposit, address(_otherToken));

        assertEq(_otherToken.balanceOf(holder), HOLDER_BALANCE);
        assertEq(_otherToken.totalSupply(), _deposit.initialLegacySupply);
        assertEq(system.governanceToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.totalSupply(), _deposit.initialGovernanceSupply);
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
        BridgedStandardErc20V2 _otherToken = _fundLegacyNonZkHolder();
        bytes32 _assetId = _otherToken.assetId();
        address _originToken = _otherToken.originToken();
        bytes memory _metadata = _otherTokenMetadata();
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

    function _assertMigrationState(uint256 _legacySupply, uint256 _governanceSupply, uint256 _migrated) internal view {
        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE - _migrated);
        assertEq(system.bridgedToken.totalSupply(), _legacySupply - _migrated);
        assertEq(system.governanceToken.balanceOf(holder), _migrated);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply + _migrated);
        assertEq(system.bridgedToken.allowance(holder, spender), HOLDER_ALLOWANCE);
    }

    function _assertDepositPending(EraDeposit memory _deposit) internal view {
        uint256 _chainId = deployedBridge.eraChainId;
        assertEq(deployedBridge.nullifier.depositHappened(_chainId, _deposit.txHash), _deposit.dataHash);
        assertEq(_deposit.token.balanceOf(holder), HOLDER_BALANCE - _deposit.amount);
        assertEq(_deposit.token.totalSupply(), _deposit.initialLegacySupply - _deposit.amount);
        assertEq(system.governanceToken.balanceOf(holder), 0);
        assertEq(system.governanceToken.totalSupply(), _deposit.initialGovernanceSupply);
        assertEq(_readL1TrackerBalance(_deposit.assetId), _deposit.initialL1Balance - _deposit.amount);
        assertEq(
            deployedBridge.tracker.chainBalance(_chainId, _deposit.assetId),
            _deposit.initialEraBalance + _deposit.amount
        );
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

    function _readL1TrackerBalance(bytes32 _assetId) internal view returns (uint256) {
        return deployedBridge.tracker.chainBalance(block.chainid, _assetId);
    }

    function _assertL1TrackerCredit(bytes32 _assetId, uint256 _before, uint256 _amount) internal view {
        assertEq(_readL1TrackerBalance(_assetId), _before + _amount);
    }

    // Resolves and validates the deployed bridge connected to the existing ZK proxy.
    function _discoverDeployedBridge() internal view virtual returns (DeployedBridge memory _bridge) {
        _bridge.vault = L1NativeTokenVault(payable(system.bridgedToken.nativeTokenVault()));
        _validateForkDependency(address(_bridge.vault), "native token vault", system.rpcUrlEnvVar);
        _bridge.router = L1AssetRouter(address(_bridge.vault.ASSET_ROUTER()));
        _bridge.nullifier = L1Nullifier(payable(address(_bridge.vault.L1_NULLIFIER())));
        _validateForkDependency(address(_bridge.router), "asset router", system.rpcUrlEnvVar);
        _validateForkDependency(address(_bridge.nullifier), "nullifier", system.rpcUrlEnvVar);
        _bridge.bridgehub = _bridge.nullifier.BRIDGE_HUB();
        _validateForkDependency(address(_bridge.bridgehub), "Bridgehub", system.rpcUrlEnvVar);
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

        _bridge.messageRoot = IMessageVerification(address(_bridge.nullifier.MESSAGE_ROOT()));
        _bridge.tracker = L1AssetTracker(address(_bridge.vault.l1AssetTracker()));
        _validateForkDependency(address(_bridge.messageRoot), "message root", system.rpcUrlEnvVar);
        _validateForkDependency(address(_bridge.tracker), "asset tracker", system.rpcUrlEnvVar);
        if (
            address(_bridge.tracker.NATIVE_TOKEN_VAULT()) != address(_bridge.vault) ||
            address(_bridge.tracker.MESSAGE_ROOT()) != address(_bridge.messageRoot)
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("tracker wiring");
        }
    }

    // Verifies that an Era-origin proxy is controlled and registered by the deployed vault.
    function _validateRegisteredEraToken(
        DeployedBridge memory _bridge,
        BridgedStandardErc20V2 _token,
        bytes32 _assetId,
        address _originToken
    ) internal view {
        if (
            _bridge.vault.tokenAddress(_assetId) != address(_token) ||
            _bridge.vault.assetId(address(_token)) != _assetId ||
            _bridge.vault.originChainId(_assetId) != _bridge.eraChainId ||
            _bridge.router.assetHandlerAddress(_assetId) != address(_bridge.vault) ||
            _token.assetId() != _assetId ||
            _token.nativeTokenVault() != address(_bridge.vault) ||
            _token.originToken() != _originToken ||
            _readProxyBeacon(address(_token)) != address(system.beacon)
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("Era token registration");
        }
        if (!_bridge.tracker.isAssetRegistered(_assetId)) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("tracker registration");
        }
    }

    // A metadata word followed by the log's sibling path. The last two metadata bytes specify
    // no settlement-layer proof and a final proof node for direct settlement on L1.
    function _newDirectSettlementProof() internal pure returns (bytes32[] memory _proof) {
        _proof = new bytes32[](L2_TO_L1_LOGS_MERKLE_TREE_DEPTH);
        uint8 _version = uint8(SUPPORTED_PROOF_METADATA_VERSION);
        _proof[0] = bytes32(abi.encodePacked(_version, uint8(_proof.length - 1), hex"0001"));
    }

    // Finalizes through the real deployed nullifier, router, vault and token implementation.
    // The synthetic proof models direct L1 settlement. Only the MessageRoot inclusion query is mocked.
    function _finalizeEraWithdrawal(
        bytes32 _assetId,
        address _originToken,
        uint256 _amount,
        bytes memory _metadata
    ) internal returns (uint256 _messageIndex) {
        _messageIndex = nextWithdrawalMessageIndex;
        nextWithdrawalMessageIndex += 1;

        bytes32[] memory _proof = _newDirectSettlementProof();
        FinalizeL1DepositParams memory _params = FinalizeL1DepositParams({
            chainId: deployedBridge.eraChainId,
            l2BatchNumber: SYNTHETIC_WITHDRAWAL_BATCH_NUMBER,
            l2MessageIndex: _messageIndex,
            l2Sender: L2_ASSET_ROUTER_ADDR,
            l2TxNumberInBatch: WITHDRAWAL_TEST_SYNTHETIC_TX_NUMBER_IN_BATCH,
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
        address _proofVerifier = address(deployedBridge.messageRoot);
        bytes memory _proofCall = abi.encodeCall(
            IMessageVerification.proveL2MessageInclusionShared,
            (
                _params.chainId,
                _params.l2BatchNumber,
                _params.l2MessageIndex,
                L2Message({
                    txNumberInBatch: _params.l2TxNumberInBatch,
                    sender: _params.l2Sender,
                    data: _params.message
                }),
                _params.merkleProof
            )
        );
        vm.mockCall(_proofVerifier, _proofCall, abi.encode(true));
        vm.expectCall(_proofVerifier, _proofCall);
        if (_assetId == deployedBridge.zkAssetId) {
            vm.expectEmit(address(system.bridgedToken));
            emit IBridgedStandardToken.BridgeMint(holder, _amount);
        }
        deployedBridge.nullifier.finalizeDeposit(_params);
        vm.clearMockedCalls();
    }

    function _withdrawalChainId(L1AssetRouter _router) internal view virtual returns (uint256) {
        return _router.ERA_CHAIN_ID();
    }

    function _otherTokenMetadata() internal view returns (bytes memory _metadata) {
        _metadata = DataEncoding.encodeTokenData(
            deployedBridge.eraChainId,
            abi.encode("Other Era Token"),
            abi.encode("OTHER"),
            abi.encode(uint8(18))
        );
    }

    function _fundLegacyNonZkHolder() internal returns (BridgedStandardErc20V2 _otherToken) {
        address _originToken = makeAddr("fork Era native non-ZK token");
        bytes32 _assetId = DataEncoding.encodeNTVAssetId(deployedBridge.eraChainId, _originToken);
        address _expectedToken = deployedBridge.vault.calculateCreate2TokenAddress(
            deployedBridge.eraChainId,
            _originToken
        );
        if (deployedBridge.vault.tokenAddress(_assetId) != address(0) || _expectedToken.code.length != 0) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();
        }

        // Finalize before the upgrade so the real vault deploys and registers the legacy proxy.
        _finalizeEraWithdrawal(_assetId, _originToken, HOLDER_BALANCE, _otherTokenMetadata());
        _otherToken = BridgedStandardErc20V2(deployedBridge.vault.tokenAddress(_assetId));
        _validateRegisteredEraToken(deployedBridge, _otherToken, _assetId, _originToken);
        if (address(_otherToken) != _expectedToken || _otherToken.balanceOf(holder) != HOLDER_BALANCE) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedWithdrawalSetup();
        }
    }

    function _fundLegacyZkHolder() internal {
        // Fund through the production withdrawal path so supply and tracker accounting stay aligned.
        _finalizeEraWithdrawal(deployedBridge.zkAssetId, system.bridgedToken.originToken(), HOLDER_BALANCE, "");
    }

    function _fundLegacyHolderAndApproveSpender() internal {
        _fundLegacyZkHolder();
        vm.prank(holder);
        system.bridgedToken.approve(spender, HOLDER_ALLOWANCE);
    }

    function _depositToEra(BridgedStandardErc20V2 _token, uint256 _amount) internal returns (EraDeposit memory _sent) {
        uint256 _chainId = deployedBridge.eraChainId;
        _sent.token = _token;
        _sent.assetId = _token.assetId();
        _sent.amount = _amount;
        _sent.initialLegacySupply = _token.totalSupply();
        _sent.initialGovernanceSupply = system.governanceToken.totalSupply();
        _sent.initialL1Balance = _readL1TrackerBalance(_sent.assetId);
        _sent.initialEraBalance = deployedBridge.tracker.chainBalance(_chainId, _sent.assetId);
        _sent.assetData = DataEncoding.encodeBridgeBurnData(_amount, makeAddr("Era recipient"), address(_token));
        _sent.dataHash = DataEncoding.encodeTxDataHash({
            _encodingVersion: NEW_ENCODING_VERSION,
            _originalCaller: holder,
            _assetId: _sent.assetId,
            _nativeTokenVault: address(deployedBridge.vault),
            _transferData: _sent.assetData
        });

        IL1Bridgehub _bridgehub = deployedBridge.bridgehub;
        uint256 _fee = _bridgehub.l2TransactionBaseCost({
            _chainId: _chainId,
            _gasPrice: tx.gasprice,
            _l2GasLimit: WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT,
            _l2GasPerPubdataByteLimit: REQUIRED_L2_GAS_PRICE_PER_PUBDATA
        });
        L2TransactionRequestTwoBridgesOuter memory _request = L2TransactionRequestTwoBridgesOuter({
            chainId: _chainId,
            mintValue: _fee,
            l2Value: 0,
            l2GasLimit: WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT,
            l2GasPerPubdataByteLimit: REQUIRED_L2_GAS_PRICE_PER_PUBDATA,
            refundRecipient: makeAddr("Era gas refund recipient"),
            secondBridgeAddress: address(deployedBridge.router),
            secondBridgeValue: 0,
            secondBridgeCalldata: DataEncoding.encodeAssetRouterBridgehubDepositData(_sent.assetId, _sent.assetData)
        });
        vm.deal(holder, _fee);
        vm.expectEmit(address(_token));
        emit IBridgedStandardToken.BridgeBurn(holder, _amount);
        vm.prank(holder);
        _sent.txHash = _bridgehub.requestL2TransactionTwoBridges{value: _fee}(_request);
        _assertDepositPending(_sent);
        (_sent.batchNumber, _sent.proof) = _publishFailureBatch(_sent.txHash);
    }

    // Simulate the chain submitting a batch with the failure log at index zero. The deployed
    // MessageRoot verifies the proof during recovery, including the actual Bridgehub transaction hash.
    function _publishFailureBatch(bytes32 _txHash) internal returns (uint256 _batchNumber, bytes32[] memory _proof) {
        uint256 _chainId = deployedBridge.eraChainId;
        L1MessageRoot _messageRoot = L1MessageRoot(address(deployedBridge.messageRoot));
        _batchNumber = _messageRoot.currentChainBatchNumber(_chainId) + 1;
        bytes32 _root = MessageHashing.getLeafHashFromLog(
            MessageHashing.getL2LogFromL1ToL2Transaction({
                _l2TxNumberInBatch: WITHDRAWAL_TEST_SYNTHETIC_TX_NUMBER_IN_BATCH,
                _l2TxHash: _txHash,
                _status: TxStatus.Failure
            })
        );
        _proof = _newDirectSettlementProof();
        bytes32 _sibling = L2_L1_LOGS_TREE_DEFAULT_LEAF_HASH;
        for (uint256 _i = 1; _i < _proof.length; _i += 1) {
            _proof[_i] = _sibling;
            _root = keccak256(abi.encodePacked(_root, _sibling));
            _sibling = keccak256(abi.encodePacked(_sibling, _sibling));
        }
        vm.prank(deployedBridge.bridgehub.getZKChain(_chainId));
        _messageRoot.addChainBatchRoot(_chainId, _batchNumber, _root);
    }

    function _claimFailedDeposit(EraDeposit memory _deposit) internal {
        L1AssetRouter _router = deployedBridge.router;
        // Anyone can submit the claim. The token refund belongs to the original L1 depositor.
        vm.prank(makeAddr("deposit recovery relayer"));
        _router.bridgeRecoverFailedTransfer({
            _chainId: deployedBridge.eraChainId,
            _depositSender: holder,
            _assetId: _deposit.assetId,
            _assetData: _deposit.assetData,
            _l2TxHash: _deposit.txHash,
            _l2BatchNumber: _deposit.batchNumber,
            _l2MessageIndex: 0,
            _l2TxNumberInBatch: WITHDRAWAL_TEST_SYNTHETIC_TX_NUMBER_IN_BATCH,
            _merkleProof: _deposit.proof
        });
    }

    function _recoverToDepositor(EraDeposit memory _deposit, address _refundToken) internal {
        uint256 _chainId = deployedBridge.eraChainId;
        vm.expectEmit(_refundToken);
        emit IERC20.Transfer(address(0), holder, _deposit.amount);
        vm.expectEmit(address(_deposit.token));
        emit IBridgedStandardToken.BridgeMint(holder, _deposit.amount);
        vm.expectEmit(address(deployedBridge.router));
        emit IL1AssetRouter.ClaimedFailedDepositAssetRouter(_chainId, _deposit.assetId, _deposit.assetData);
        _claimFailedDeposit(_deposit);

        assertEq(deployedBridge.nullifier.depositHappened(_chainId, _deposit.txHash), bytes32(0));
        assertEq(_readL1TrackerBalance(_deposit.assetId), _deposit.initialL1Balance);
        assertEq(deployedBridge.tracker.chainBalance(_chainId, _deposit.assetId), _deposit.initialEraBalance);
    }

    function _recoverGovernanceZk(EraDeposit memory _deposit) internal {
        _recoverToDepositor(_deposit, address(system.governanceToken));

        assertEq(system.bridgedToken.balanceOf(holder), HOLDER_BALANCE - _deposit.amount);
        assertEq(system.bridgedToken.totalSupply(), _deposit.initialLegacySupply - _deposit.amount);
        assertEq(system.governanceToken.balanceOf(holder), _deposit.amount);
        assertEq(system.governanceToken.totalSupply(), _deposit.initialGovernanceSupply + _deposit.amount);
    }

    function _migrateLegacyBalance(uint256 _amount) internal {
        vm.expectEmit(address(system.bridgedToken));
        emit IERC20.Transfer(holder, address(0), _amount);
        vm.expectEmit(address(system.governanceToken));
        emit IERC20.Transfer(address(0), holder, _amount);
        vm.expectEmit(address(system.bridgedToken));
        emit BridgedStandardErc20V2.BalanceMigrated(holder, _amount);
        vm.prank(holder);
        system.bridgedToken.migrateBalance(_amount);
    }

    function _expectMigrationToFailWithoutMinterRole(uint256 _amount) internal {
        vm.expectRevert(
            _accessControlMissingRoleError(address(system.bridgedToken), system.governanceToken.MINTER_ROLE())
        );
        vm.prank(holder);
        system.bridgedToken.migrateBalance(_amount);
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

contract BridgedZkMigrationUpgradeMainnetScript is
    BridgedZkMigrationUpgradeTest,
    BridgeMigrationMainnetConfig,
    EraZkWithdrawalV31ProofFixture
{
    error BridgedZkMigrationUpgradeMainnetScript__UnexpectedProofFixture(string reason);
    error BridgedZkMigrationUpgradeMainnetScript__MissingLegacyBalance(address holder);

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

    function test_ARealEraWithdrawalPreservesTrackerAccountingAfterLegacyMigration() public {
        RealWithdrawal memory _fixture = _getRealWithdrawalFixture();
        FinalizeL1DepositParams memory _withdrawal = _fixture.params;
        _revertIfRealWithdrawalIsInvalid(_withdrawal);
        MigrationWithdrawalState memory _before = _readMigrationWithdrawalState(_fixture);
        if (_before.holderLegacyBalance == 0) {
            revert BridgedZkMigrationUpgradeMainnetScript__MissingLegacyBalance(_fixture.legacyHolder);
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
        if (deployedBridge.eraChainId != _withdrawal.chainId) {
            revert BridgedZkMigrationUpgradeMainnetScript__UnexpectedProofFixture("Check the origin chain");
        }
        if (
            deployedBridge.nullifier.isWithdrawalFinalized(
                _withdrawal.chainId,
                _withdrawal.l2BatchNumber,
                _withdrawal.l2MessageIndex
            )
        ) {
            revert BridgedZkMigrationUpgradeMainnetScript__UnexpectedProofFixture(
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
            revert BridgedZkMigrationUpgradeMainnetScript__UnexpectedProofFixture(
                "Refresh the withdrawal message and proof together"
            );
        }
    }

    function _getRealWithdrawalFixture() internal view returns (RealWithdrawal memory) {
        FinalizeL1DepositParams memory _withdrawal = _getRealV31EraZkWithdrawal();
        L1MessageRoot _root = L1MessageRoot(address(deployedBridge.messageRoot));
        if (
            deployedBridge.zkAssetId != V31_WITHDRAWAL_ASSET_ID ||
            _root.v31UpgradeChainBatchNumber(_withdrawal.chainId) != V31_UPGRADE_BATCH_NUMBER ||
            _withdrawal.l2BatchNumber < V31_UPGRADE_BATCH_NUMBER ||
            _root.chainBatchRoots(_withdrawal.chainId, _withdrawal.l2BatchNumber) != V31_WITHDRAWAL_BATCH_ROOT
        ) {
            revert BridgedZkMigrationUpgradeMainnetScript__UnexpectedProofFixture(
                "Check the mainnet asset ID, fork pin and post-v31 batch root"
            );
        }
        return RealWithdrawal(_withdrawal, V31_LEGACY_HOLDER, V31_WITHDRAWAL_RECIPIENT, V31_WITHDRAWAL_AMOUNT);
    }

    function _setUpNetwork() internal override {
        vm.createSelectFork("mainnet", V31_REAL_PROOF_FORK_BLOCK);
        NetworkConfig memory _config = _getNetworkConfig();
        _validateForkChainId(_config.chainId, MAINNET_RPC_URL_ENV_VAR);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new BridgeMigrationMainnet(),
                new GenerateBridgedZkMigrationUpgradeCalldataMainnet(),
                _getNetworkConfig(),
                MAINNET_RPC_URL_ENV_VAR
            );
    }
}

contract BridgedZkMigrationUpgradeSepoliaScript is BridgedZkMigrationScriptTest, BridgeMigrationSepoliaConfig {
    function test_TheGeneratedCalldataGrantsMintingAndUpgradesThePublicBeacon() public {
        _grantMintingPermissionThenUpgradeBeacon();

        bytes32 _minterRole = system.governanceToken.MINTER_ROLE();
        assertEq(system.beacon.implementation(), address(system.implementation));
        assertTrue(system.governanceToken.hasRole(_minterRole, address(system.bridgedToken)));
        assertFalse(system.governanceToken.hasRole(_minterRole, address(system.implementation)));
        assertEq(system.bridgedToken.BRIDGED_ZK_TOKEN(), address(system.bridgedToken));
        assertEq(address(system.bridgedToken.L1_ZK_TOKEN()), address(system.governanceToken));
    }

    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", SEPOLIA_BRIDGED_ZK_MIGRATION_FORK_BLOCK);
        NetworkConfig memory _config = _getNetworkConfig();
        _validateForkChainId(_config.chainId, SEPOLIA_RPC_URL_ENV_VAR);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new BridgeMigrationSepolia(),
                new GenerateBridgedZkMigrationUpgradeCalldataSepolia(),
                _getNetworkConfig(),
                SEPOLIA_RPC_URL_ENV_VAR
            );
    }
}

contract BridgedZkMigrationUpgradeSepoliaStageScript is
    BridgedZkMigrationUpgradeTest,
    SepoliaStageBridgeMigrationConfig
{
    function _discoverDeployedBridge() internal view override returns (DeployedBridge memory _bridge) {
        _bridge = super._discoverDeployedBridge();
        L1MessageRoot _root = L1MessageRoot(address(_bridge.messageRoot));
        if (
            _bridge.zkAssetId != Stage.ASSET_ID ||
            _root.v31UpgradeChainBatchNumber(_bridge.eraChainId) != Stage.V31_UPGRADE_BATCH
        ) {
            revert BridgedZkMigrationUpgradeTest__UnexpectedDeployedBridge("staging v31 bridge");
        }
    }

    // The staging router reports ERA_CHAIN_ID 270. This token is registered to chain 499.
    function _withdrawalChainId(L1AssetRouter) internal pure override returns (uint256) {
        return Stage.ERA_CHAIN_ID;
    }

    function _setUpNetwork() internal override {
        vm.createSelectFork("sepolia", Stage.FORK_BLOCK);
        _validateForkChainId(SEPOLIA_CHAIN_ID, SEPOLIA_RPC_URL_ENV_VAR);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory) {
        return
            _deployAndGenerateUpgradeCalldata(
                new DeploySepoliaStageBridgeMigration(),
                new GenerateSepoliaStageBridgeMigrationCalldata(),
                _getNetworkConfig(),
                SEPOLIA_RPC_URL_ENV_VAR
            );
    }
}
