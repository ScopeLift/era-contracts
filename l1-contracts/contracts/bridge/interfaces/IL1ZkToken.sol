// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title IL1ZkToken
/// @author [ScopeLift](https://scopelift.co)
/// @custom:security-contact security@zksync.io
/// @notice The minting interface used to migrate bridged ZK to L1 governance balances.
interface IL1ZkToken {
    /// @notice Mints governance tokens to a recipient.
    /// @param _to The recipient of the tokens.
    /// @param _amount The number of tokens in raw units.
    /// @dev The caller must have the token's minter role.
    function mint(address _to, uint256 _amount) external;
}
