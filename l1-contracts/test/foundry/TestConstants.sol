// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

string constant NEW_PRIORITY_REQUEST_SIGNATURE = "NewPriorityRequest(uint256,bytes32,uint64,(uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256[4],bytes,bytes,uint256[],bytes,bytes),bytes[])";
address constant RAND_ADDRESS = address(0xDEAD);
uint256 constant ERA_MAINNET_CHAIN_ID = 324;

// Setup values for the local Era-to-Ethereum withdrawal fixture.
uint256 constant WITHDRAWAL_TEST_MAX_ZK_CHAINS = 10;
uint256 constant WITHDRAWAL_TEST_POST_DIAMOND_UPGRADE_FIRST_BATCH = 1;
uint256 constant WITHDRAWAL_TEST_POST_LEGACY_BRIDGE_UPGRADE_FIRST_BATCH = 1;
uint256 constant WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_BATCH = 1;
uint256 constant WITHDRAWAL_TEST_LEGACY_BRIDGE_LAST_DEPOSIT_TX_NUMBER = 0;
bytes32 constant WITHDRAWAL_TEST_TOKEN_PROXY_HASH_PLACEHOLDER = bytes32(uint256(1));
uint256 constant WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT = 1_000_000;
uint256 constant WITHDRAWAL_TEST_MAX_ZK_AMOUNT = 1_000_000 ether;
