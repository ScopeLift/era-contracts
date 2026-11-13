// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {StdStorage, stdStorage} from "forge-std/Test.sol";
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
import {INativeTokenVault} from "contracts/bridge/ntv/INativeTokenVault.sol";
import {IL1NativeTokenVault} from "contracts/bridge/ntv/IL1NativeTokenVault.sol";
import {IL1Nullifier, FinalizeL1DepositParams} from "contracts/bridge/interfaces/IL1Nullifier.sol";
import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";
import {IBridgehub, L2TransactionRequestTwoBridgesOuter} from "contracts/bridgehub/IBridgehub.sol";
import {ICTMDeploymentTracker} from "contracts/bridgehub/ICTMDeploymentTracker.sol";
import {IMessageRoot} from "contracts/bridgehub/IMessageRoot.sol";
import {BridgehubL2TransactionRequest, L2Message} from "contracts/common/Messaging.sol";
import {ETH_TOKEN_ADDRESS, REQUIRED_L2_GAS_PRICE_PER_PUBDATA} from "contracts/common/Config.sol";
import {WithdrawalAlreadyFinalized} from "contracts/common/L1ContractErrors.sol";
import {DataEncoding} from "contracts/common/libraries/DataEncoding.sol";
import {L2_ASSET_ROUTER_ADDR, L2_NATIVE_TOKEN_VAULT_ADDR, L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR} from "contracts/common/l2-helpers/L2ContractAddresses.sol";
import {DummyBridgehubSetter} from "contracts/dev-contracts/test/DummyBridgehubSetter.sol";
import {TestnetERC20Token} from "contracts/dev-contracts/TestnetERC20Token.sol";
import {AddressAliasHelper} from "contracts/vendor/AddressAliasHelper.sol";
import {L1ZkTokenDeploymentHelpers} from "test/helpers/L1ZkTokenDeploymentHelpers.sol";
import {RecordingEraMessenger} from "test/helpers/RecordingEraMessenger.sol";
import {RecordingEraChain} from "test/helpers/RecordingEraChain.sol";

// Both chains share a local EVM but have separate contracts and explicit chain-ID handoffs.
// Only message delivery, proof acceptance and the operator queue are emulated. In particular,
// return delivery executes the calldata produced by the real L1 router against the real L2 NTV.
abstract contract EraEthereumWithdrawalsTest is L1ZkTokenDeploymentHelpers {
    error EraEthereumWithdrawalsTest__InvalidGenesis();
    error EraEthereumWithdrawalsTest__InvalidTransport();
    error EraEthereumWithdrawalsTest__LegacySetupFailed();
    error EraEthereumWithdrawalsTest__TokenAlreadyBridged();

    struct SystemUnderTest {
        DummyBridgehubSetter bridgehub;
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

    uint256 internal constant L1_CHAIN_ID = 1;
    uint256 internal constant ERA_CHAIN_ID = 324;
    uint256 internal constant LEGACY_ZK_AMOUNT = 100 ether;
    uint256 internal constant LEGACY_OTHER_AMOUNT = 100e6;
    uint256 internal constant ZK_AMOUNT = 25 ether;
    uint256 internal constant OTHER_AMOUNT = 25e6;
    uint256 internal constant RETURN_FEE = 0.01 ether;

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
        _amount = _bound(_amount, 1, 1_000_000 ether);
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
        assertEq(system.l1Vault.chainBalance(ERA_CHAIN_ID, system.zkAssetId), 0);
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
        assertEq(system.l1Vault.chainBalance(ERA_CHAIN_ID, system.otherAssetId), 0);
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
        uint256 _chainBalanceBefore = system.l1Vault.chainBalance(ERA_CHAIN_ID, _ethAssetId);
        uint256 _zkChainBalanceBefore = system.l1Vault.chainBalance(ERA_CHAIN_ID, system.zkAssetId);
        uint256 _requestCountBefore = system.chain.requestCount();

        vm.expectRevert(bytes("ERC20: burn amount exceeds balance"));
        vm.prank(ethereumRecipient);
        system.bridgehub.requestL2TransactionTwoBridges{value: RETURN_FEE}(_request);

        assertEq(ethereumRecipient.balance, RETURN_FEE);
        assertEq(address(system.l1Vault).balance, _vaultEthBefore);
        assertEq(system.l1Vault.chainBalance(ERA_CHAIN_ID, _ethAssetId), _chainBalanceBefore);
        assertEq(system.l1Vault.chainBalance(ERA_CHAIN_ID, system.zkAssetId), _zkChainBalanceBefore);
        assertEq(system.chain.requestCount(), _requestCountBefore);
        assertEq(system.bridgedZk.balanceOf(ethereumRecipient), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), LEGACY_ZK_AMOUNT + ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(eraRecipient), 0);
    }

    function test_AFailedGovernanceMintCanBeRetriedOncePermissionIsRestored() public {
        FinalizeL1DepositParams memory _withdrawal = _initiateEraWithdrawal(system.eraZk, ethereumRecipient, ZK_AMOUNT);
        vm.chainId(L1_CHAIN_ID);
        system.governanceToken.revokeRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedZk));

        vm.expectRevert(_governanceMintUnauthorizedError());
        _finalizeWithdrawal(_withdrawal);

        assertFalse(
            system.nullifier.isWithdrawalFinalized(ERA_CHAIN_ID, _withdrawal.l2BatchNumber, _withdrawal.l2MessageIndex)
        );
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), 0);
        assertEq(system.governanceToken.totalSupply(), 0);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
        assertEq(system.eraZk.balanceOf(address(system.eraVault)), LEGACY_ZK_AMOUNT + ZK_AMOUNT);

        system.governanceToken.grantRole(system.governanceToken.MINTER_ROLE(), address(system.bridgedZk));
        _finalizeWithdrawal(_withdrawal);
        assertTrue(
            system.nullifier.isWithdrawalFinalized(ERA_CHAIN_ID, _withdrawal.l2BatchNumber, _withdrawal.l2MessageIndex)
        );
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), ZK_AMOUNT);

        vm.expectRevert(WithdrawalAlreadyFinalized.selector);
        _finalizeWithdrawal(_withdrawal);
        assertEq(system.governanceToken.balanceOf(ethereumRecipient), ZK_AMOUNT);
        assertEq(system.governanceToken.totalSupply(), ZK_AMOUNT);
        assertEq(system.bridgedZk.totalSupply(), LEGACY_ZK_AMOUNT);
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
                l2GasLimit: 1_000_000,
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
        _withdrawal = FinalizeL1DepositParams({
            chainId: ERA_CHAIN_ID,
            l2BatchNumber: 2,
            l2MessageIndex: _messageIndex,
            l2Sender: _message.sender,
            l2TxNumberInBatch: 0,
            message: _message.data,
            merkleProof: new bytes32[](0)
        });
        vm.chainId(L1_CHAIN_ID);
        system.chain.acceptWithdrawal(
            2,
            _messageIndex,
            L2Message({txNumberInBatch: 0, sender: _message.sender, data: _message.data})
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

    // Preserve production genesis storage as well as runtime/immutables at the fixed system address.
    // Recording constructor writes avoids hardcoded storage-layout offsets.
    function _copyRecordedConstructorState(address _prototype, address _destination) internal {
        (, bytes32[] memory _writtenSlots) = vm.accesses(_prototype);
        if (_writtenSlots.length == 0 || _destination.code.length != 0) {
            revert EraEthereumWithdrawalsTest__InvalidGenesis();
        }
        vm.etch(_destination, _prototype.code);
        for (uint256 _index; _index < _writtenSlots.length; _index += 1) {
            vm.store(_destination, _writtenSlots[_index], vm.load(_prototype, _writtenSlots[_index]));
        }
    }
}

contract EraEthereumWithdrawalsLocal is EraEthereumWithdrawalsTest {
    using stdStorage for StdStorage;

    function _fundEraToken(IERC20 _token, uint256 _amount) internal override {
        TestnetERC20Token(address(_token)).mint(eraHolder, _amount);
    }

    function _setUpNetwork() internal override {
        vm.chainId(L1_CHAIN_ID);
    }

    function _fetchOrDeploySystem() internal override returns (SystemUnderTest memory _system) {
        address _proxyAdmin = makeAddr("Withdrawal bridge proxy admin");
        address _weth = makeAddr("Withdrawal bridge WETH");
        DummyBridgehubSetter _bridgehubImplementation = new DummyBridgehubSetter(L1_CHAIN_ID, address(this), 10);
        _system.bridgehub = DummyBridgehubSetter(
            address(
                new TransparentUpgradeableProxy(
                    address(_bridgehubImplementation),
                    _proxyAdmin,
                    abi.encodeCall(_bridgehubImplementation.initialize, (address(this)))
                )
            )
        );
        _system.chain = new RecordingEraChain(address(_system.bridgehub), address(this));
        _system.bridgehub.setZKChain(ERA_CHAIN_ID, address(_system.chain));
        bytes32 _baseTokenAssetId = DataEncoding.encodeNTVAssetId(L1_CHAIN_ID, ETH_TOKEN_ADDRESS);
        stdstore
            .target(address(_system.bridgehub))
            .sig("baseTokenAssetId(uint256)")
            .with_key(ERA_CHAIN_ID)
            .checked_write(_baseTokenAssetId);

        L1Nullifier _nullifierImplementation = new L1Nullifier(
            IBridgehub(address(_system.bridgehub)),
            ERA_CHAIN_ID,
            address(_system.chain)
        );
        _system.nullifier = L1Nullifier(
            payable(
                address(
                    new TransparentUpgradeableProxy(
                        address(_nullifierImplementation),
                        _proxyAdmin,
                        abi.encodeCall(_nullifierImplementation.initialize, (address(this), 1, 1, 1, 0))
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
        _system.l1Router.setNativeTokenVault(INativeTokenVault(address(_system.l1Vault)));
        _system.nullifier.setL1AssetRouter(address(_system.l1Router));
        _system.nullifier.setL1NativeTokenVault(IL1NativeTokenVault(address(_system.l1Vault)));
        _system.l1Vault.registerEthToken();
        _system.bridgehub.setAddresses(
            address(_system.l1Router),
            ICTMDeploymentTracker(address(0)),
            IMessageRoot(address(0)),
            address(0)
        );
        _system.governanceToken = _deployL1ZkTokenBytecodeFixture();

        _installEraContracts(_system, _baseTokenAssetId, _weth);
        vm.chainId(L1_CHAIN_ID);
    }

    function _installEraContracts(SystemUnderTest memory _system, bytes32 _baseTokenAssetId, address _weth) internal {
        vm.chainId(ERA_CHAIN_ID);
        address _aliasedOwner = AddressAliasHelper.applyL1ToL2Alias(address(this));
        UpgradeableBeacon _eraBeacon = new UpgradeableBeacon(address(new BridgedStandardERC20()));
        vm.record();
        L2AssetRouter _routerPrototype = new L2AssetRouter(
            L1_CHAIN_ID,
            ERA_CHAIN_ID,
            address(_system.l1Router),
            address(0),
            _baseTokenAssetId,
            _aliasedOwner
        );
        _copyRecordedConstructorState(address(_routerPrototype), L2_ASSET_ROUTER_ADDR);
        vm.record();
        L2NativeTokenVault _vaultPrototype = new L2NativeTokenVault(
            L1_CHAIN_ID,
            _aliasedOwner,
            bytes32(uint256(1)),
            address(0),
            address(_eraBeacon),
            true,
            _weth,
            _baseTokenAssetId
        );
        _copyRecordedConstructorState(address(_vaultPrototype), L2_NATIVE_TOKEN_VAULT_ADDR);
        _system.eraRouter = L2AssetRouter(L2_ASSET_ROUTER_ADDR);
        _system.eraVault = L2NativeTokenVault(L2_NATIVE_TOKEN_VAULT_ADDR);
        if (
            _system.eraRouter.owner() != _aliasedOwner ||
            _system.eraRouter.L1_ASSET_ROUTER() != address(_system.l1Router) ||
            _system.eraRouter.assetHandlerAddress(_baseTokenAssetId) != L2_NATIVE_TOKEN_VAULT_ADDR ||
            _system.eraVault.owner() != _aliasedOwner ||
            address(_system.eraVault.bridgedTokenBeacon()) != address(_eraBeacon) ||
            address(_system.eraVault.ASSET_ROUTER()) != L2_ASSET_ROUTER_ADDR
        ) {
            revert EraEthereumWithdrawalsTest__InvalidGenesis();
        }
        RecordingEraMessenger _messenger = new RecordingEraMessenger();
        vm.etch(L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR, address(_messenger).code);
        _system.messenger = RecordingEraMessenger(L2_TO_L1_MESSENGER_SYSTEM_CONTRACT_ADDR);
        // These are external ERC20 dependencies, not fixtures for the real Era ZK implementation.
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
