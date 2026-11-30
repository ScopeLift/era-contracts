// SPDX-License-Identifier: MIT
pragma solidity ^0.8.21;

string constant NEW_PRIORITY_REQUEST_SIGNATURE = "NewPriorityRequest(uint256,bytes32,uint64,(uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256[4],bytes,bytes,uint256[],bytes,bytes),bytes[])";
address constant RAND_ADDRESS = address(0xDEAD);
uint256 constant ERA_MAINNET_CHAIN_ID = 324;

// Setup values for the local Era-to-Ethereum withdrawal fixture.
uint256 constant WITHDRAWAL_TEST_MAX_ZK_CHAINS = 10;
bytes32 constant WITHDRAWAL_TEST_TOKEN_PROXY_HASH_PLACEHOLDER = bytes32(uint256(1));
uint256 constant WITHDRAWAL_TEST_RETURN_L2_GAS_LIMIT = 1_000_000;
uint256 constant WITHDRAWAL_TEST_MAX_ZK_AMOUNT = 1_000_000 ether;
uint256 constant WITHDRAWAL_TEST_MAX_NON_ZK_AMOUNT = 1e12;

// Synthetic withdrawals on the bridge migration forks.
uint256 constant WITHDRAWAL_TEST_REPEATED_WITHDRAWAL_COUNT = 5;
uint16 constant WITHDRAWAL_TEST_SYNTHETIC_TX_NUMBER_IN_BATCH = 1;

string constant MAINNET_RPC_URL_ENV_VAR = "MAINNET_RPC_URL";
string constant SEPOLIA_RPC_URL_ENV_VAR = "SEPOLIA_RPC_URL";
