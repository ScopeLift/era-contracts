// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

library SepoliaStageBridgeMigrationFixture {
    uint256 internal constant FORK_BLOCK = 12_171_000;
    uint256 internal constant SEPOLIA_CHAIN_ID = 11_155_111;
    uint256 internal constant ERA_CHAIN_ID = 499;
    uint256 internal constant V31_UPGRADE_BATCH = 79_365;
    address internal constant BRIDGED_ZK_TOKEN = 0xF41D4478f1D6B8A096c0369B05c0B24AE00cc2DF;
    address internal constant SHARED_BEACON = 0xD8b3C9Dde71e13470B59e1e6DA97Bf21142A1A75;
    address internal constant EXPECTED_IMPLEMENTATION = 0x570600157acD222ba6F666c7a8193080355a6435;
    string internal constant NETWORK_PREFIX = "SEPOLIA_STAGE";
    bytes32 internal constant ASSET_ID = 0xd7912bfd25000ee1b3355167866f960a61787b79cd2c7e791036fe6e85a73823;
}
