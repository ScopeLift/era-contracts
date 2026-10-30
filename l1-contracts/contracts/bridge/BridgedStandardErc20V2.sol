// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20Metadata} from "@openzeppelin/contracts-v4/token/ERC20/extensions/IERC20Metadata.sol";
import {BridgedStandardERC20} from "./BridgedStandardERC20.sol";
import {IL1ZkToken} from "./interfaces/IL1ZkToken.sol";

/// @title BridgedStandardErc20V2
/// @author [ScopeLift](https://scopelift.co)
/// @custom:security-contact security@zksync.io
/// @notice Converts legacy bridged ZK balances and new bridge mints into L1 governance tokens.
/// @dev Upgrade the existing beacon to this implementation after granting the bridged-ZK proxy the
/// L1 token's minter role. Immutable configuration adds no proxy storage. Other proxies using the
/// beacon retain legacy minting behavior. The constructor requires matching token decimals. Delegations do
/// not transfer; holders must delegate on L1. Legacy bridge burns remain unchanged.
contract BridgedStandardErc20V2 is BridgedStandardERC20 {
    /// @notice Emitted when a holder exchanges legacy ZK for L1 governance tokens.
    /// @param account The holder whose legacy tokens were burned and governance tokens minted.
    /// @param amount The number of tokens exchanged in raw units.
    event BalanceMigrated(address indexed account, uint256 amount);

    /// @notice Thrown when the bridged-ZK proxy has no code.
    error BridgedStandardErc20V2__InvalidBridgedZkToken();

    /// @notice Thrown when the L1 token has no code or is the legacy proxy itself.
    error BridgedStandardErc20V2__InvalidL1ZkToken();

    /// @notice Thrown when the legacy and governance tokens use different decimals.
    /// @param legacyDecimals The existing bridged-ZK token's decimals.
    /// @param governanceDecimals The L1 governance token's decimals.
    error BridgedStandardErc20V2__DecimalsMismatch(uint8 legacyDecimals, uint8 governanceDecimals);

    /// @notice Thrown when migration is called through a proxy other than bridged ZK.
    error BridgedStandardErc20V2__NotBridgedZkToken();

    /// @notice The only proxy whose balances and bridge mints can migrate.
    address public immutable BRIDGED_ZK_TOKEN;

    /// @notice The governance token minted one-for-one in exchange for legacy ZK.
    IL1ZkToken public immutable L1_ZK_TOKEN;

    /// @param _bridgedZkToken The existing bridged-ZK proxy address.
    /// @param _l1ZkToken The deployed L1 governance token address.
    constructor(address _bridgedZkToken, IL1ZkToken _l1ZkToken) {
        if (_bridgedZkToken.code.length == 0) {
            revert BridgedStandardErc20V2__InvalidBridgedZkToken();
        }
        if (address(_l1ZkToken).code.length == 0 || address(_l1ZkToken) == _bridgedZkToken) {
            revert BridgedStandardErc20V2__InvalidL1ZkToken();
        }
        uint8 _legacyDecimals = BridgedStandardERC20(_bridgedZkToken).decimals();
        uint8 _governanceDecimals = IERC20Metadata(address(_l1ZkToken)).decimals();
        if (_legacyDecimals != _governanceDecimals) {
            revert BridgedStandardErc20V2__DecimalsMismatch(_legacyDecimals, _governanceDecimals);
        }
        BRIDGED_ZK_TOKEN = _bridgedZkToken;
        L1_ZK_TOKEN = _l1ZkToken;
    }

    /// @notice Mints L1 governance tokens for ZK withdrawals or recovery, and legacy tokens for
    /// every other asset. Only the native token vault may call this method.
    /// @param _to The recipient of the minted tokens.
    /// @param _amount The number of tokens to mint in raw units.
    /// @dev For ZK, BridgeMint records an L1 governance mint without increasing legacy supply.
    function bridgeMint(address _to, uint256 _amount) external override onlyNTV {
        if (_isBridgedZkToken()) {
            L1_ZK_TOKEN.mint(_to, _amount);
        } else {
            _mint(_to, _amount);
        }
        emit BridgeMint(_to, _amount);
    }

    /// @notice Burns the caller's legacy ZK and mints the same amount of L1 governance tokens
    /// to the caller. Holders may migrate all or part of their balance without an approval.
    /// @param _amount The number of legacy tokens to migrate in raw units.
    /// @dev A failed governance mint reverts the burn atomically. Zero amounts are permitted,
    /// consistent with ERC20 minting and burning.
    function migrateBalance(uint256 _amount) external {
        _revertIfNotBridgedZkToken();
        _burn(msg.sender, _amount);
        L1_ZK_TOKEN.mint(msg.sender, _amount);
        emit BalanceMigrated(msg.sender, _amount);
    }

    /// @notice Returns whether execution is through the configured bridged-ZK proxy.
    function _isBridgedZkToken() internal view returns (bool) {
        return address(this) == BRIDGED_ZK_TOKEN;
    }

    /// @notice Rejects migration outside the configured bridged-ZK proxy.
    function _revertIfNotBridgedZkToken() internal view {
        if (!_isBridgedZkToken()) {
            revert BridgedStandardErc20V2__NotBridgedZkToken();
        }
    }
}
