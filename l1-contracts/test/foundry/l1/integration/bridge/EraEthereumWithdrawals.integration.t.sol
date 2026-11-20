// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";
import {Strings} from "@openzeppelin/contracts-v4/utils/Strings.sol";
import {UpgradeableBeacon} from "@openzeppelin/contracts-v4/proxy/beacon/UpgradeableBeacon.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts-v4/proxy/transparent/TransparentUpgradeableProxy.sol";
import {BridgedStandardERC20} from "contracts/bridge/BridgedStandardERC20.sol";
import {BridgedStandardErc20V2} from "contracts/bridge/BridgedStandardErc20V2.sol";
import {L1Nullifier} from "contracts/bridge/L1Nullifier.sol";
import {L1AssetRouter} from "contracts/bridge/asset-router/L1AssetRouter.sol";
import {L2AssetRouter} from "contracts/bridge/asset-router/L2AssetRouter.sol";
import {NEW_ENCODING_VERSION} from "contracts/bridge/asset-router/IAssetRouterBase.sol";
import {L1NativeTokenVault} from "contracts/bridge/ntv/L1NativeTokenVault.sol";
import {L2NativeTokenVault} from "contracts/bridge/ntv/L2NativeTokenVault.sol";
import {INativeTokenVaultBase} from "contracts/bridge/ntv/INativeTokenVaultBase.sol";
import {IL1NativeTokenVault} from "contracts/bridge/ntv/IL1NativeTokenVault.sol";
import {IL1Nullifier, FinalizeL1DepositParams} from "contracts/bridge/interfaces/IL1Nullifier.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {IL1Bridgehub} from "contracts/core/bridgehub/IL1Bridgehub.sol";
import {L1Bridgehub} from "contracts/core/bridgehub/L1Bridgehub.sol";
import {L2TransactionRequestTwoBridgesOuter} from "contracts/core/bridgehub/IBridgehubBase.sol";
import {ICTMDeploymentTracker} from "contracts/core/ctm-deployment/ICTMDeploymentTracker.sol";
import {IMessageRootBase} from "contracts/core/message-root/IMessageRoot.sol";
import {L1MessageRoot} from "contracts/core/message-root/L1MessageRoot.sol";
import {L1AssetTracker} from "contracts/bridge/asset-tracker/L1AssetTracker.sol";
import {L2AssetTracker} from "contracts/bridge/asset-tracker/L2AssetTracker.sol";
import {MAX_TOKEN_BALANCE} from "contracts/bridge/asset-tracker/IAssetTrackerBase.sol";
import {MessageHashing} from "contracts/common/libraries/MessageHashing.sol";
import {BridgehubL2TransactionRequest, L2Message} from "contracts/common/Messaging.sol";
import {
    ETH_TOKEN_ADDRESS,
    MAINNET_CHAIN_ID as L1_CHAIN_ID,
    REQUIRED_L2_GAS_PRICE_PER_PUBDATA
} from "contracts/common/Config.sol";
import {WithdrawalAlreadyFinalized, InvalidProof} from "contracts/common/L1ContractErrors.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";
import {
    L2_ASSET_ROUTER_ADDR,
    L2_NATIVE_TOKEN_VAULT_ADDR,
    L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR,
    L2_ASSET_TRACKER_ADDR,
    L2_CHAIN_ASSET_HANDLER_ADDR,
    L2_SYSTEM_CONTEXT_SYSTEM_CONTRACT_ADDR
} from "contracts/common/l2-helpers/L2ContractAddresses.sol";
import {DummyChainAssetHandler} from "contracts/dev-contracts/test/DummyChainAssetHandler.sol";
import {RecordingEraSystemContext} from "test/helpers/RecordingEraSystemContext.sol";
import {TestnetERC20Token} from "contracts/dev-contracts/TestnetERC20Token.sol";
import {AddressAliasHelper} from "contracts/vendor/AddressAliasHelper.sol";
import {L1ZkTokenDeploymentHelpers} from "test/helpers/L1ZkTokenDeploymentHelpers.sol";
import {RecordingEraMessenger} from "test/helpers/RecordingEraMessenger.sol";
import {RecordingEraChain} from "test/helpers/RecordingEraChain.sol";
import {
    ERA_MAINNET_CHAIN_ID as ERA_CHAIN_ID,
    WITHDRAWAL_TEST_MAX_ZK_CHAINS,
    WITHDRAWAL_TEST_POST_DIAMOND_UPGRADE_FIRST_BATCH,
    WITHDRAWAL_TEST_POST_LEGACY_BRIDGE_UPGRADE_FIRST_BATCH,
    WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_BATCH,
    WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_TX_NUMBER,
    WITHDRAWAL_TEST_TOKEN_PROXY_HASH_PLACEHOLDER,
    WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT,
    WITHDRAWAL_TEST_MAX_ZK_AMOUNT
} from "test/foundry/TestConstants.sol";
import {SystemContractsArgs} from "../l2-tests-abstract/Utils.sol";
import {L2UtilsBase} from "../l2-tests-in-l1-context/L2UtilsBase.sol";

// Both chains share a local EVM but have separate contracts and explicit chain-ID handoffs.
// Message delivery and the operator queue/batch submission are emulated. The real MessageRoot
// verifies locally constructed Merkle proofs; this does not exercise rollup execution/proving.
// Return delivery executes the real L1 router calldata against the real L2 router and vault.
abstract contract EraEthereumWithdrawalsTest is L1ZkTokenDeploymentHelpers {
    error EraEthereumWithdrawalsTest__InvalidGenesis();
    error EraEthereumWithdrawalsTest__InvalidTransport();
    error EraEthereumWithdrawalsTest__LegacySetupFailed();
    error EraEthereumWithdrawalsTest__TokenAlreadyBridged();

    struct SystemUnderTest {
        L1Bridgehub bridgehub;
        L1MessageRoot messageRoot;
        L1AssetTracker l1Tracker;
        L2AssetTracker eraTracker;
        L1Nullifier nullifier;
        L1AssetRouter l1Router;
        L1NativeTokenVault l1Vault;
        L2AssetRouter eraRouter;
        L2NativeTokenVault eraVault;
        UpgradeableBeacon l1Beacon;
        IL1ZkToken governanceToken;
        IERC20 eraZk;
        IERC20 eraOther;
        IERC20 eraNewOther;
        BridgedStandardErc20V2 bridgedZk;
        BridgedStandardErc20V2 bridgedOther;
        RecordingEraMessenger messenger;
        RecordingEraChain chain;
        bytes32 zkAssetId;
        bytes32 otherAssetId;
    }

    uint256 internal constant LEGACY_ZK_AMOUNT = 100 ether;
    uint256 internal constant LEGACY_OTHER_AMOUNT = 100e6;
    uint256 internal constant ZK_AMOUNT = 25 ether;
    uint256 internal constant OTHER_AMOUNT = 25e6;
    uint256 internal constant RETURN_FEE = 0.01 ether;
    bytes32 internal constant PROOF_METADATA = bytes32(uint256(0x01010001) << 224);
    bytes32 internal constant PROOF_SIBLING = keccak256("Unrelated log in the local batch");

    SystemUnderTest internal system;
    address internal eraHolder;
    address internal ethereumRecipient;
    address internal eraRecipient;
    address internal legacyHolder;

    function setUp() public virtual {
        _setUpNetwork();
        eraHolder = makeAddr("Era withdrawal holder");
        ethereumRecipient = makeAddr("Ethereum withdrawal recipient");
        eraRecipient = makeAddr("Era return recipient");
        legacyHolder = makeAddr("Pre-upgrade bridged token holder");
        system = _fetchOrDeploySystem();

        // Establish backed legacy balances through both real vaults before upgrading the beacon.
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraZk, legacyHolder, LEGACY_ZK_AMOUNT));
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraOther, legacyHolder, LEGACY_OTHER_AMOUNT));
        system.bridgedZk = BridgedStandardErc20V2(system.l1Vault.tokenAddress(system.zkAssetId));
        system.bridgedOther = BridgedStandardErc20V2(system.l1Vault.tokenAddress(system.otherAssetId));
        if (
            system.bridgedZk.balanceOf(legacyHolder) != LEGACY_ZK_AMOUNT ||
            system.bridgedOther.balanceOf(legacyHolder) != LEGACY_OTHER_AMOUNT ||
            system.eraZk.balanceOf(address(system.eraVault)) != LEGACY_ZK_AMOUNT ||
            system.eraOther.balanceOf(address(system.eraVault)) != LEGACY_OTHER_AMOUNT
        ) {
            revert EraEthereumWithdrawalsTest__LegacySetupFailed();
        }
        system.governanceToken.grantRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedZk));
        system.l1Beacon.upgradeTo(
            address(new BridgedStandardErc20V2(address(system.bridgedZk), system.governanceToken))
        );
    }

    function testFuzz_EraZkWithdrawalsMintGovernanceTokensOnEthereum(uint256 _amount) public {
        _amount = _bound(_amount, 1, WITHDRAWAL_TEST_MAX_ZK_AMOUNT);
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraZk, ethereumRecipient, _amount));

        assertEq(system.eraZk.balanceOf(eraHolder), 0);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), LEGACY_ZK_AMOUNT + _amount);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), _amount);
        assertEq(system.governanceToken.totalSupply(), _amount);
        assertEq(system.bridgedZk.balanceOf(ethereumRecipient), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.bridgedZk.balanceOf(address(system.l1Vault)), 0);
        assertEq(system.l1Vault.tokenAddress(system.zkAssetId), address(system.bridgedZk));
        assertEq(system.l1Vault.assetId(address(system.bridgedZk)), system.zkAssetId);
        assertEq(system.l1Vault.originChainId(system.zkAssetId), ERA_CHAIN_ID);
    }

    function testFuzz_PartialLegacyMigrationPreservesAccountingThroughLaterBridgeTransfers(
        uint256 _migrationAmount,
        uint256 _withdrawalAmount
    ) public {
        _migrationAmount = _bound(_migrationAmount, 1, LEGACY_ZK_AMOUNT - 1);
        _withdrawalAmount = _bound(_withdrawalAmount, 1, WITHDRAWAL_TEST_MAX_ZK_AMOUNT);

        _assertSettledZkAccounting(LEGACY_ZK_AMOUNT, 0, LEGACY_ZK_AMOUNT, 0);
        vm.prank(legacyHolder);
        system.bridgedZk.migrateBalance(_migrationAmount);
        // Conversion changes representation, without moving escrow or spending tracker credit.
        _assertSettledZkAccounting(LEGACY_ZK_AMOUNT - _migrationAmount, _migrationAmount, LEGACY_ZK_AMOUNT, 0);
        assertEq(system.governanceToken.balanceOf(legacyHolder), _migrationAmount);

        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraZk, ethereumRecipient, _withdrawalAmount));
        _assertSettledZkAccounting(
            LEGACY_ZK_AMOUNT - _migrationAmount,
            _migrationAmount + _withdrawalAmount,
            LEGACY_ZK_AMOUNT + _withdrawalAmount,
            0
        );
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), _withdrawalAmount);

        uint256 _remainingLegacy = LEGACY_ZK_AMOUNT - _migrationAmount;
        _requestReturnToEra(system.zkAssetId, address(system.bridgedZk), legacyHolder, _remainingLegacy);
        _deliverLatestRequestOnEra();
        _assertSettledZkAccounting(
            0,
            _migrationAmount + _withdrawalAmount,
            LEGACY_ZK_AMOUNT + _withdrawalAmount,
            _remainingLegacy
        );
        assertEq(system.eraZk.balanceOf(eraRecipient), _remainingLegacy);
        assertEq(system.governanceToken.balanceOf(legacyHolder), _migrationAmount);
    }

    function testFuzz_EraWithdrawalsSucceedAfterAllLegacyZkIsMigrated(uint256 _amount) public {
        _amount = _bound(_amount, 1, WITHDRAWAL_TEST_MAX_ZK_AMOUNT);
        vm.prank(legacyHolder);
        system.bridgedZk.migrateBalance(LEGACY_ZK_AMOUNT);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT, LEGACY_ZK_AMOUNT, 0);

        FinalizeL1DepositParams memory _withdrawal = _initiateEraWithdrawal(system.eraZk, ethereumRecipient, _amount);
        _finalizeWithdrawal(_withdrawal);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT + _amount, LEGACY_ZK_AMOUNT + _amount, 0);
        assertEq(system.governanceToken.balanceOf(legacyHolder), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), _amount);
        assertEq(system.bridgedZk.balanceOf(legacyHolder), 0);
        assertEq(system.bridgedZk.balanceOf(ethereumRecipient), 0);

        vm.expectRevert(WithdrawalAlreadyFinalized.selector);
        _finalizeWithdrawal(_withdrawal);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT + _amount, LEGACY_ZK_AMOUNT + _amount, 0);
    }

    function testFuzz_EraNonZkTokensReturnToEraAfterBeingWithdrawnToEthereum(uint256 _amount) public {
        _amount = _bound(_amount, 1, 1e12);
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraOther, ethereumRecipient, _amount));

        assertEq(system.eraOther.balanceOf(eraHolder), 0);
        assertEq(system.eraOther.balanceOf(address(system.eraVault)), LEGACY_OTHER_AMOUNT + _amount);
        assertEq(system.bridgedOther.balanceOf(ethereumRecipient), _amount);
        assertEq(system.bridgedOther.totalSupply(), LEGACY_OTHER_AMOUNT + _amount);
        assertEq(system.bridgedOther.decimals(), 6);
        assertEq(system.bridgedOther.originToken(), address(system.eraOther));
        assertEq(system.governanceToken.totalSupply(), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);

        _requestReturnToEra(system.otherAssetId, address(system.bridgedOther), ethereumRecipient, _amount);
        _deliverLatestRequestOnEra();

        assertEq(system.bridgedOther.balanceOf(ethereumRecipient), 0);
        assertEq(system.bridgedOther.totalSupply(), LEGACY_OTHER_AMOUNT);
        assertEq(system.eraOther.balanceOf(eraRecipient), _amount);
        assertEq(system.eraOther.balanceOf(address(system.eraVault)), LEGACY_OTHER_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), 0);
    }

    function testFuzz_FirstTimeEraNonZkWithdrawalsDeployTokensThroughTheUpgradedBeacon(uint256 _amount) public {
        _amount = _bound(_amount, 1, 1e12);
        bytes32 _assetId = DataEncoding.encodeNTVAssetId(ERA_CHAIN_ID, address(system.eraNewOther));
        address _expectedToken = system.l1Vault.calculateCreate2TokenAddress(ERA_CHAIN_ID, address(system.eraNewOther));
        if (system.l1Vault.tokenAddress(_assetId) != address(0) || _expectedToken.code.length != 0) {
            revert EraEthereumWithdrawalsTest__TokenAlreadyBridged();
        }

        // The beacon is already upgraded, and this asset has never had an L1 counterpart.
        FinalizeL1DepositParams memory _withdrawal = _initiateEraWithdrawal(
            system.eraNewOther,
            ethereumRecipient,
            _amount
        );
        _finalizeWithdrawal(_withdrawal);

        BridgedStandardErc20V2 _bridgedToken = BridgedStandardErc20V2(system.l1Vault.tokenAddress(_assetId));
        bytes32 _beaconSlot = bytes32(uint256(keccak256("eip1967.proxy.beacon")) - 1);
        assertEq(address(_bridgedToken), _expectedToken);
        assertEq(address(uint160(uint256(vm.load(address(_bridgedToken), _beaconSlot)))), address(system.l1Beacon));
        assertEq(_bridgedToken.BRIDGED_ZK_TOKEN(), address(system.bridgedZk));
        assertEq(address(_bridgedToken.L1_ZK_TOKEN()), address(system.governanceToken));
        assertEq(_bridgedToken.nativeTokenVault(), address(system.l1Vault));
        assertEq(_bridgedToken.originToken(), address(system.eraNewOther));
        assertEq(_bridgedToken.assetId(), _assetId);
        assertEq(_bridgedToken.name(), "New Era non-ZK dependency");
        assertEq(_bridgedToken.symbol(), "NEW");
        assertEq(_bridgedToken.decimals(), 6);
        assertEq(system.l1Vault.assetId(address(_bridgedToken)), _assetId);
        assertEq(system.l1Vault.originChainId(_assetId), ERA_CHAIN_ID);
        assertEq(system.l1Router.assetHandlerAddress(_assetId), address(system.l1Vault));

        assertEq(system.eraNewOther.balanceOf(eraHolder), 0);
        assertEq(system.eraNewOther.balanceOf(address(system.eraVault)), _amount);
        assertEq(_bridgedToken.balanceOf(ethereumRecipient), _amount);
        assertEq(_bridgedToken.totalSupply(), _amount);
        assertEq(_bridgedToken.balanceOf(address(system.l1Vault)), 0);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), 0);
        assertEq(system.governanceToken.totalSupply(), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertTrue(
            system.nullifier.isWithdrawalFinalized(ERA_CHAIN_ID, _withdrawal.l2BatchNumber, _withdrawal.l2MessageIndex)
        );
    }

    function test_RevertIf_NonZkRecipientsTryToMigrateTheirBridgedBalance() public {
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraOther, ethereumRecipient, OTHER_AMOUNT));

        vm.expectRevert(BridgedStandardErc20V2.BridgedStandardErc20V2__NotBridgedZkToken.selector);
        vm.prank(ethereumRecipient);
        system.bridgedOther.migrateBalance(OTHER_AMOUNT);

        assertEq(system.bridgedOther.balanceOf(ethereumRecipient), OTHER_AMOUNT);
        assertEq(system.bridgedOther.totalSupply(), LEGACY_OTHER_AMOUNT + OTHER_AMOUNT);
        assertEq(system.eraOther.balanceOf(address(system.eraVault)), LEGACY_OTHER_AMOUNT + OTHER_AMOUNT);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), 0);
        assertEq(system.governanceToken.totalSupply(), 0);
    }

    function test_LegacyZkBalancesBurnOnEthereumAndReleaseOriginalTokensOnEra() public {
        _requestReturnToEra(system.zkAssetId, address(system.bridgedZk), legacyHolder, LEGACY_ZK_AMOUNT);
        _deliverLatestRequestOnEra();

        assertEq(system.bridgedZk.balanceOf(legacyHolder), 0);
        assertEq(system.bridgedZk.totalSupply(), 0);
        assertEq(system.eraZk.balanceOf(eraRecipient), LEGACY_ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), 0);
        assertEq(system.eraZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), 0);
        assertEq(system.l1Tracker.chainBalance(L1_CHAIN_ID, system.zkAssetId), 0);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId), MAX_TOKEN_BALANCE);
    }

    function test_LegacyNonZkBalancesBurnOnEthereumAndReleaseOriginalTokensOnEra() public {
        _requestReturnToEra(system.otherAssetId, address(system.bridgedOther), legacyHolder, LEGACY_OTHER_AMOUNT);
        _deliverLatestRequestOnEra();

        assertEq(system.bridgedOther.balanceOf(legacyHolder), 0);
        assertEq(system.bridgedOther.totalSupply(), 0);
        assertEq(system.eraOther.balanceOf(eraRecipient), LEGACY_OTHER_AMOUNT);
        assertEq(system.eraOther.balanceOf(address(system.eraVault)), 0);
        assertEq(system.eraOther.totalSupply(), LEGACY_OTHER_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), 0);
        assertEq(system.l1Tracker.chainBalance(L1_CHAIN_ID, system.otherAssetId), 0);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.otherAssetId), MAX_TOKEN_BALANCE);
    }

    function test_RevertIf_GovernanceOnlyRecipientsTryToReturnTheOriginalEraZkAsset() public {
        _finalizeWithdrawal(_initiateEraWithdrawal(system.eraZk, ethereumRecipient, ZK_AMOUNT));
        L2TransactionRequestTwoBridgesOuter memory _request = _returnRequest(
            system.zkAssetId,
            address(system.bridgedZk),
            ZK_AMOUNT
        );
        vm.deal(ethereumRecipient, RETURN_FEE);
        uint256 _vaultEthBefore = address(system.l1Vault).balance;
        bytes32 _ethAssetId = DataEncoding.encodeNTVAssetId(L1_CHAIN_ID, ETH_TOKEN_ADDRESS);
        uint256 _chainBalanceBefore = system.l1Tracker.chainBalance(ERA_CHAIN_ID, _ethAssetId);
        uint256 _zkChainBalanceBefore = system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId);
        uint256 _requestCountBefore = system.chain.requestCount();

        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(ethereumRecipient);
        system.bridgehub.requestL2TransactionTwoBridges{value: RETURN_FEE}(_request);

        assertEq(ethereumRecipient.balance, RETURN_FEE);
        assertEq(address(system.l1Vault).balance, _vaultEthBefore);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, _ethAssetId), _chainBalanceBefore);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId), _zkChainBalanceBefore);
        assertEq(system.chain.requestCount(), _requestCountBefore);
        assertEq(system.bridgedZk.balanceOf(ethereumRecipient), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), LEGACY_ZK_AMOUNT + ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(eraRecipient), 0);
    }

    function test_AFailedWithdrawalAfterFullMigrationRollsBackTrackerAccountingBeforeRetry() public {
        vm.prank(legacyHolder);
        system.bridgedZk.migrateBalance(LEGACY_ZK_AMOUNT);
        FinalizeL1DepositParams memory _withdrawal = _initiateEraWithdrawal(system.eraZk, ethereumRecipient, ZK_AMOUNT);
        system.governanceToken.revokeRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedZk));

        vm.expectRevert(_governanceMintUnauthorizedError());
        _finalizeWithdrawal(_withdrawal);
        _assertUnclaimedWithdrawalAfterMigration(_withdrawal);

        system.governanceToken.grantRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedZk));
        _finalizeWithdrawal(_withdrawal);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT + ZK_AMOUNT, LEGACY_ZK_AMOUNT + ZK_AMOUNT, 0);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);

        vm.expectRevert(WithdrawalAlreadyFinalized.selector);
        _finalizeWithdrawal(_withdrawal);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT + ZK_AMOUNT, LEGACY_ZK_AMOUNT + ZK_AMOUNT, 0);
    }

    function test_AnInvalidWithdrawalProofAfterMigrationPreservesTrackerAccounting() public {
        vm.prank(legacyHolder);
        system.bridgedZk.migrateBalance(LEGACY_ZK_AMOUNT);
        FinalizeL1DepositParams memory _withdrawal = _initiateEraWithdrawal(system.eraZk, ethereumRecipient, ZK_AMOUNT);
        _withdrawal.merkleProof[1] = bytes32(uint256(PROOF_SIBLING) ^ 1);
        vm.expectRevert(InvalidProof.selector);
        _finalizeWithdrawal(_withdrawal);
        _assertUnclaimedWithdrawalAfterMigration(_withdrawal);

        _withdrawal.merkleProof[1] = PROOF_SIBLING;
        _finalizeWithdrawal(_withdrawal);
        _assertSettledZkAccounting(0, LEGACY_ZK_AMOUNT + ZK_AMOUNT, LEGACY_ZK_AMOUNT + ZK_AMOUNT, 0);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);
    }

    // This conservation equation is scoped to this fixture: governance supply is minted only by
    // conversions and ZK withdrawals. It is not a global invariant for unrelated governance mints.
    function _assertSettledZkAccounting(
        uint256 _legacySupply,
        uint256 _governanceSupply,
        uint256 _withdrawnFromEra,
        uint256 _returnedToEra
    ) internal view {
        uint256 _escrow = _withdrawnFromEra - _returnedToEra;
        assertTrue(system.l1Tracker.isAssetRegistered(system.zkAssetId));
        assertTrue(system.eraTracker.isAssetRegistered(system.zkAssetId));
        assertEq(system.bridgedZk.totalSupply(), _legacySupply);
        assertEq(system.governanceToken.totalSupply(), _governanceSupply);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), _escrow);
        assertEq(system.l1Tracker.chainBalance(L1_CHAIN_ID, system.zkAssetId), _escrow);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId), MAX_TOKEN_BALANCE - _escrow);
        assertEq(system.eraTracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId), MAX_TOKEN_BALANCE - _escrow);
        assertEq(_legacySupply + _governanceSupply, _escrow);
        (uint256 _withdrawn, uint256 _returned) = system.eraTracker.interopInfo(system.zkAssetId);
        assertEq(_withdrawn, _withdrawnFromEra);
        assertEq(_returned, _returnedToEra);
    }

    function _assertUnclaimedWithdrawalAfterMigration(FinalizeL1DepositParams memory _withdrawal) internal view {
        assertFalse(
            system.nullifier.isWithdrawalFinalized(ERA_CHAIN_ID, _withdrawal.l2BatchNumber, _withdrawal.l2MessageIndex)
        );
        assertEq(system.bridgedZk.totalSupply(), 0);
        assertEq(system.governanceToken.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.balanceOf(legacyHolder), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), 0);
        assertEq(system.l1Tracker.chainBalance(L1_CHAIN_ID, system.zkAssetId), LEGACY_ZK_AMOUNT);
        assertEq(system.l1Tracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId), MAX_TOKEN_BALANCE - LEGACY_ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), LEGACY_ZK_AMOUNT + ZK_AMOUNT);
        assertEq(
            system.eraTracker.chainBalance(ERA_CHAIN_ID, system.zkAssetId),
            MAX_TOKEN_BALANCE - LEGACY_ZK_AMOUNT - ZK_AMOUNT
        );
    }

    function _returnRequest(
        bytes32 _assetId,
        address _l1Token,
        uint256 _amount
    ) internal view returns (L2TransactionRequestTwoBridgesOuter memory) {
        return
            L2TransactionRequestTwoBridgesOuter({
                chainId: ERA_CHAIN_ID,
                mintValue: RETURN_FEE,
                l2Value: 0,
                l2GasLimit: WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT,
                l2GasPerPubdataByteLimit: REQUIRED_L2_GAS_PRICE_PER_PUBDATA,
                refundRecipient: address(0),
                secondBridgeAddress: address(system.l1Router),
                secondBridgeValue: 0,
                secondBridgeCalldata: bytes.concat(
                    NEW_ENCODING_VERSION,
                    abi.encode(_assetId, DataEncoding.encodeBridgeBurnData(_amount, eraRecipient, _l1Token))
                )
            });
    }

    function _governanceMintUnauthorizedError() internal view returns (bytes memory) {
        return
            abi.encodePacked(
                "AccessControl: account ",
                Strings.toHexString(uint160(address(system.bridgedZk)), 20),
                " is missing role ",
                Strings.toHexString(uint256(system.governanceToken.MINTER_ROLE()), 32)
            );
    }

    function _fundEraToken(IERC20 _token, uint256 _amount) internal virtual;

    function _setUpNetwork() internal virtual;

    function _fetchOrDeploySystem() internal virtual returns (SystemUnderTest memory);

    function _initiateEraWithdrawal(
        IERC20 _token,
        address _ethereumRecipient,
        uint256 _amount
    ) internal returns (FinalizeL1DepositParams memory _withdrawal) {
        vm.chainId(ERA_CHAIN_ID);
        _fundEraToken(_token, _amount);
        vm.prank(eraHolder);
        _token.approve(address(system.eraVault), _amount);
        uint256 _messageIndex = system.messenger.messageCount();
        bytes32 _assetId = DataEncoding.encodeNTVAssetId(ERA_CHAIN_ID, address(_token));
        vm.prank(eraHolder);
        system.eraRouter.withdraw(
            _assetId,
            DataEncoding.encodeBridgeBurnData(_amount, _ethereumRecipient, address(_token))
        );
        RecordingEraMessenger.Message memory _message = system.messenger.message(_messageIndex);
        if (
            system.messenger.messageCount() != _messageIndex + 1 ||
            _message.chainId != ERA_CHAIN_ID ||
            _message.sender != L2_ASSET_ROUTER_ADDR
        ) {
            revert EraEthereumWithdrawalsTest__InvalidTransport();
        }
        uint256 _batchNumber = _messageIndex + 1;
        bytes32[] memory _proof = new bytes32[](2);
        _proof[0] = PROOF_METADATA;
        _proof[1] = PROOF_SIBLING;
        _withdrawal = FinalizeL1DepositParams({
            chainId: ERA_CHAIN_ID,
            l2BatchNumber: _batchNumber,
            l2MessageIndex: 0,
            l2Sender: _message.sender,
            l2TxNumberInBatch: 0,
            message: _message.data,
            merkleProof: _proof
        });
        vm.chainId(L1_CHAIN_ID);
        bytes32 _leaf = MessageHashing.getLeafHashFromMessage(
            L2Message({txNumberInBatch: 0, sender: _message.sender, data: _message.data})
        );
        system.chain.publishBatchRoot(
            address(system.messageRoot),
            _batchNumber,
            keccak256(abi.encodePacked(_leaf, PROOF_SIBLING))
        );
    }

    function _finalizeWithdrawal(FinalizeL1DepositParams memory _withdrawal) internal {
        vm.chainId(L1_CHAIN_ID);
        system.nullifier.finalizeDeposit(_withdrawal);
    }

    function _requestReturnToEra(bytes32 _assetId, address _l1Token, address _holder, uint256 _amount) internal {
        vm.chainId(L1_CHAIN_ID);
        vm.deal(_holder, RETURN_FEE);
        L2TransactionRequestTwoBridgesOuter memory _request = _returnRequest(_assetId, _l1Token, _amount);
        vm.prank(_holder);
        system.bridgehub.requestL2TransactionTwoBridges{value: RETURN_FEE}(_request);
    }

    function _deliverLatestRequestOnEra() internal {
        uint256 _requestCount = system.chain.requestCount();
        if (_requestCount == 0) {
            revert EraEthereumWithdrawalsTest__InvalidTransport();
        }
        BridgehubL2TransactionRequest memory _request = system.chain.request(_requestCount - 1);
        if (
            _request.sender != address(system.l1Router) ||
            _request.contractL2 != L2_ASSET_ROUTER_ADDR ||
            _request.l2Value != 0
        ) {
            revert EraEthereumWithdrawalsTest__InvalidTransport();
        }
        vm.chainId(ERA_CHAIN_ID);
        vm.prank(AddressAliasHelper.applyL1ToL2Alias(_request.sender));
        (bool _success, bytes memory _returnData) = _request.contractL2.call(_request.l2Calldata);
        if (!_success) {
            assembly ("memory-safe") {
                revert(add(_returnData, 0x20), mload(_returnData))
            }
        }
        vm.chainId(L1_CHAIN_ID);
    }
}

contract EraEthereumWithdrawalsLocal is EraEthereumWithdrawalsTest {
    function _fundEraToken(IERC20 _token, uint256 _amount) internal override {
        TestnetERC20Token(address(_token)).mint(eraHolder, _amount);
    }

    function _setUpNetwork() internal override {
        vm.chainId(L1_CHAIN_ID);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory _system) {
        address _proxyAdmin = makeAddr("Withdrawal bridge proxy admin");
        address _weth = makeAddr("Withdrawal bridge WETH");
        bytes32 _baseTokenAssetId = DataEncoding.encodeNTVAssetId(L1_CHAIN_ID, ETH_TOKEN_ADDRESS);
        L1Bridgehub _bridgehubImplementation = new L1Bridgehub(address(this), WITHDRAWAL_TEST_MAX_ZK_CHAINS);
        _system.bridgehub = L1Bridgehub(
            address(
                new TransparentUpgradeableProxy(
                    address(_bridgehubImplementation),
                    _proxyAdmin,
                    abi.encodeCall(_bridgehubImplementation.initialize, (address(this)))
                )
            )
        );
        DummyChainAssetHandler _chainAssetHandler = new DummyChainAssetHandler();
        L1MessageRoot _messageRootImplementation = new L1MessageRoot(
            address(_system.bridgehub),
            ERA_CHAIN_ID,
            address(_chainAssetHandler)
        );
        _system.messageRoot = L1MessageRoot(
            address(
                new TransparentUpgradeableProxy(
                    address(_messageRootImplementation),
                    _proxyAdmin,
                    abi.encodeCall(_messageRootImplementation.initialize, ())
                )
            )
        );
        // The ecosystem deployer takes the Era endpoint from its config. The recorder needs this Bridgehub
        // and must exist before the nullifier and router can be constructed with its address.
        _system.chain = new RecordingEraChain(
            address(_system.bridgehub),
            address(this),
            ERA_CHAIN_ID,
            _baseTokenAssetId
        );
        L1Nullifier _nullifierImplementation = new L1Nullifier(
            IL1Bridgehub(address(_system.bridgehub)),
            IMessageRootBase(address(_system.messageRoot)),
            ERA_CHAIN_ID,
            address(_system.chain)
        );
        _system.nullifier = L1Nullifier(
            payable(
                address(
                    new TransparentUpgradeableProxy(
                        address(_nullifierImplementation),
                        _proxyAdmin,
                        abi.encodeCall(
                            _nullifierImplementation.initialize,
                            (
                                address(this),
                                WITHDRAWAL_TEST_POST_DIAMOND_UPGRADE_FIRST_BATCH,
                                WITHDRAWAL_TEST_POST_LEGACY_BRIDGE_UPGRADE_FIRST_BATCH,
                                WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_BATCH,
                                WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_TX_NUMBER
                            )
                        )
                    )
                )
            )
        );
        L1AssetRouter _routerImplementation = new L1AssetRouter(
            _weth,
            address(_system.bridgehub),
            address(_system.nullifier),
            ERA_CHAIN_ID,
            address(_system.chain)
        );
        _system.l1Router = L1AssetRouter(
            payable(
                address(
                    new TransparentUpgradeableProxy(
                        address(_routerImplementation),
                        _proxyAdmin,
                        abi.encodeCall(_routerImplementation.initialize, (address(this)))
                    )
                )
            )
        );
        _system.l1Beacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        L1NativeTokenVault _vaultImplementation = new L1NativeTokenVault(
            _weth,
            address(_system.l1Router),
            IL1Nullifier(address(_system.nullifier))
        );
        _system.l1Vault = L1NativeTokenVault(
            payable(
                address(
                    new TransparentUpgradeableProxy(
                        address(_vaultImplementation),
                        _proxyAdmin,
                        abi.encodeCall(_vaultImplementation.initialize, (address(this), address(_system.l1Beacon)))
                    )
                )
            )
        );
        _system.bridgehub.setAddresses(
            address(_system.l1Router),
            ICTMDeploymentTracker(address(0)),
            IMessageRootBase(address(_system.messageRoot)),
            address(_chainAssetHandler),
            address(0)
        );
        L1AssetTracker _trackerImplementation = new L1AssetTracker(
            address(_system.bridgehub),
            address(_system.l1Vault),
            address(_system.messageRoot)
        );
        _system.l1Tracker = L1AssetTracker(
            address(
                new TransparentUpgradeableProxy(
                    address(_trackerImplementation),
                    _proxyAdmin,
                    abi.encodeCall(_trackerImplementation.initialize, (address(this)))
                )
            )
        );
        _system.l1Tracker.setAddresses();
        _system.l1Vault.setAssetTracker(address(_system.l1Tracker));
        _system.l1Router.setNativeTokenVault(INativeTokenVaultBase(address(_system.l1Vault)));
        _system.nullifier.setL1AssetRouter(address(_system.l1Router));
        _system.nullifier.setL1NativeTokenVault(IL1NativeTokenVault(address(_system.l1Vault)));
        _system.l1Vault.registerEthToken();
        _system.bridgehub.addChainTypeManager(address(this));
        _system.bridgehub.registerAlreadyDeployedZKChain(ERA_CHAIN_ID, address(_system.chain));
        _system.governanceToken = _deployL1ZkTokenBytecodeFixture();

        _installEraContracts(_system, _baseTokenAssetId, _weth);
        vm.chainId(L1_CHAIN_ID);
    }

    function _installEraContracts(SystemUnderTest memory _system, bytes32 _baseTokenAssetId, address _weth) internal {
        vm.chainId(ERA_CHAIN_ID);
        address _aliasedOwner = AddressAliasHelper.applyL1ToL2Alias(address(this));
        UpgradeableBeacon _eraBeacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        SystemContractsArgs memory _args;
        _args.l1ChainId = L1_CHAIN_ID;
        _args.eraChainId = ERA_CHAIN_ID;
        _args.l1AssetRouter = address(_system.l1Router);
        _args.l2TokenBeacon = address(_eraBeacon);
        _args.l2TokenProxyBytecodeHash = WITHDRAWAL_TEST_TOKEN_PROXY_HASH_PLACEHOLDER;
        _args.aliasedOwner = _aliasedOwner;

        vm.etch(L2_CHAIN_ASSET_HANDLER_ADDR, address(new DummyChainAssetHandler()).code);
        vm.etch(L2_SYSTEM_CONTEXT_SYSTEM_CONTRACT_ADDR, address(new RecordingEraSystemContext(L1_CHAIN_ID)).code);
        L2UtilsBase.deployAssetTracker(L1_CHAIN_ID, _baseTokenAssetId);
        L2UtilsBase.deployAssetRouter(_args, _baseTokenAssetId);
        vm.etch(L2_NATIVE_TOKEN_VAULT_ADDR, address(new L2NativeTokenVault()).code);
        L2UtilsBase.initializeNativeTokenVault(_args, _baseTokenAssetId, _weth);

        _system.eraRouter = L2AssetRouter(L2_ASSET_ROUTER_ADDR);
        _system.eraVault = L2NativeTokenVault(L2_NATIVE_TOKEN_VAULT_ADDR);
        _system.eraTracker = L2AssetTracker(L2_ASSET_TRACKER_ADDR);
        if (
            _system.eraRouter.owner() != _aliasedOwner ||
            address(_system.eraRouter.L1_ASSET_ROUTER()) != address(_system.l1Router) ||
            _system.eraRouter.assetHandlerAddress(_baseTokenAssetId) != L2_NATIVE_TOKEN_VAULT_ADDR ||
            _system.eraVault.owner() != _aliasedOwner ||
            address(_system.eraVault.bridgedTokenBeacon()) != address(_eraBeacon)
        ) {
            revert EraEthereumWithdrawalsTest__InvalidGenesis();
        }
        vm.etch(L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR, address(new RecordingEraMessenger()).code);
        _system.messenger = RecordingEraMessenger(L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR);
        _system.eraZk = new TestnetERC20Token("Era ZK dependency", "ZK", 18);
        _system.eraOther = new TestnetERC20Token("Era non-ZK dependency", "OTHER", 6);
        _system.eraNewOther = new TestnetERC20Token("New Era non-ZK dependency", "NEW", 6);
        _system.eraVault.registerToken(address(_system.eraZk));
        _system.eraVault.registerToken(address(_system.eraOther));
        _system.eraVault.registerToken(address(_system.eraNewOther));
        _system.zkAssetId = DataEncoding.encodeNTVAssetId(ERA_CHAIN_ID, address(_system.eraZk));
        _system.otherAssetId = DataEncoding.encodeNTVAssetId(ERA_CHAIN_ID, address(_system.eraOther));
    }
}
