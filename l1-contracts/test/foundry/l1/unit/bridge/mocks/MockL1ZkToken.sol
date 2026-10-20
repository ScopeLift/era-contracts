// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IL1ZkToken} from "contracts/bridge/interfaces/IL1ZkToken.sol";

/// forge-lint: disable-next-item(mixed-case-function, mixed-case-variable)
contract MockL1ZkToken is IL1ZkToken {
    error MockL1ZkToken__MintFailed();

    address public lastParam__mint_to;
    uint256 public lastParam__mint_amount;
    bool public mintReverts;

    function __set_mint_reverts(bool _reverts) external {
        mintReverts = _reverts;
    }

    function mint(address _to, uint256 _amount) external {
        if (mintReverts) {
            revert MockL1ZkToken__MintFailed();
        }
        lastParam__mint_to = _to;
        lastParam__mint_amount = _amount;
    }
}
