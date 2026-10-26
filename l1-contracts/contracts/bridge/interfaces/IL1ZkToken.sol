// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IAccessControl} from "@openzeppelin/contracts-v4/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts-v4/token/ERC20/IERC20.sol";

/// @title IL1ZkToken
/// @author [ScopeLift](https://scopelift.co)
/// @custom:security-contact security@zksync.io
/// @notice The interface for initializing, administering, and minting L1 ZK governance tokens.
interface IL1ZkToken is IERC20, IAccessControl {
    /// @notice Returns the role that permits minting governance tokens.
    /// @return The minter role identifier.
    function MINTER_ROLE() external view returns (bytes32);

    /// @notice Initializes the token metadata, role administration, and initial supply.
    /// @param _admin The default, minter-role, and burner-role administrator.
    /// @param _mintReceiver The recipient of the initial supply.
    /// @param _mintAmount The initial token supply in raw units.
    /// @dev Callable once. Minting permissions must be granted separately.
    function initialize(address _admin, address _mintReceiver, uint256 _mintAmount) external;

    /// @notice Mints governance tokens to a recipient.
    /// @param _to The recipient of the tokens.
    /// @param _amount The number of tokens in raw units.
    /// @dev The caller must have the token's minter role.
    function mint(address _to, uint256 _amount) external;
}
