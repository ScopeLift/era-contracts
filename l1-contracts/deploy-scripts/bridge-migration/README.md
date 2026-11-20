# Bridged ZK migration deployment

These scripts are currently **locked to Foundry tests**. They create `BridgedStandardErc20V2`
and generate upgrade calldata only inside the test EVM. Do not run them with `forge script`, including
dry runs. Fork testing uses Ethereum Foundry (`forge`), not EraVM mode.
The implementation is configured by constructor immutables. Its initializers are disabled, and the
existing bridged token must **not** be initialized or have its metadata reinitialized during this upgrade.

After activation, ZK bridge mints issue L1 governance tokens directly. Existing legacy balances can
be exchanged through `migrateBalance`. Bridge burns still consume legacy tokens, so holders with
only governance tokens cannot bridge those balances back through the legacy bridge.

## Configuration

[`BridgeMigrationMainnet.sol`](./BridgeMigrationMainnet.sol) and
[`BridgeMigrationSepolia.sol`](./BridgeMigrationSepolia.sol) define the network parameters shared by
the deployment scripts, calldata generation scripts, and fork tests.

| Network | Bridged ZK proxy                             | Shared beacon                                | Expected current implementation              |
| ------- | -------------------------------------------- | -------------------------------------------- | -------------------------------------------- |
| Mainnet | `0x66A5cFB2e9c529f14FE6364Ad1075dF3a649C0A5` | `0xb3618AbcbA795588C43eA602dD0Cd6E952A85a6A` | `0xEA3c8d61A4B5476310975C13964a6Da6eF1dED49` |
| Sepolia | `0x2569600E58850a0AaD61F7Dd2569516C3d909521` | `0xdc02065eFB949dd1a05b999E20aC005FA45D38aF` | `0x0C292f401c5dD61349FBd5729A5FDfDcd11D5648` |

The beacon and implementation addresses are recorded in
[`gateway-upgrade-ecosystem.toml` for Mainnet](../../upgrade-envs/v0.26.0-gateway/outputs/mainnet/gateway-upgrade-ecosystem.toml)
and [Sepolia](../../upgrade-envs/v0.26.0-gateway/outputs/testnet/gateway-upgrade-ecosystem.toml).
The proxy beacon slots and dependency state were checked at Mainnet block **26,280,000** and Sepolia
block **12,005,100**, the blocks used by the integration suite. The
[official network address list](https://docs.zksync.io/zksync-protocol/contracts/l1-contracts/zk-chain-addresses)
also identifies the native token vaults.

Supply the following exported environment variables; `.env.example` documents their names without
values. Scripts never read a signing key. RPC URLs are only needed for read-only fork testing while locked.

- `MAINNET_RPC_URL` / `SEPOLIA_RPC_URL`: archive-capable Ethereum RPCs for the named Foundry aliases.
- `MAINNET_L1_ZK_TOKEN` / `SEPOLIA_L1_ZK_TOKEN`: the initialized L1 governance-token proxy.
- `MAINNET_MINTER_ROLE_ADMIN` / `SEPOLIA_MINTER_ROLE_ADMIN`: the nonzero address that will execute
  the minter-role grant. Both scripts verify that it holds the role returned by `getRoleAdmin(MINTER_ROLE)`.
- `MAINNET_BRIDGE_MIGRATION_IMPLEMENTATION` / `SEPOLIA_BRIDGE_MIGRATION_IMPLEMENTATION`: the address
  produced by the corresponding deployment, when generating upgrade calldata.

The shared network configs reject a wrong chain before reading any network-specific environment input.
The scripts check that the bridged token uses the configured beacon, that the beacon has code and an
owner, and that it points to the expected old implementation. They also check L1 token initialization
and minter-role authority. An unexpected old implementation aborts the run. Review that change before
updating the network configuration. The `BridgedStandardErc20V2` constructor checks that both token
addresses have code, are distinct, and report matching decimals.

Calldata generation compares the supplied implementation's entire runtime bytecode with this
checkout's compiled migration, including its immutable token addresses. A forwarding proxy or another
build is rejected even if it exposes the expected getters. Generate calldata with the same checkout and
compiler settings used for deployment. Its reference implementation exists only in the simulation
and is never broadcast or included in the governance calls.

## Deployment lock

Both base `run()` entrypoints first require Foundry's `TestGroup` execution context, before reading
configuration or creating contracts. Every `forge script` invocation that evaluates `run()` is
rejected, including dry runs and broadcasts. There is no environment variable, CLI option, or public function that unlocks them.
The deployment script also contains no `vm.broadcast` / `vm.startBroadcast` call. Enabling deployment
requires a deliberate, reviewed source change to remove the guard and restore transaction recording.

This guard protects these scripts; it cannot prevent someone from writing another script or deploying
compiled bytecode independently. Foundry can also replay previously generated transaction artifacts
without invoking `run()` through its resume mode. Temporary transaction artifacts generated during
this task have been removed. Do not restore or replay earlier artifacts.

After deployment is explicitly authorized in the future, restore the broadcast boundary and review
its dry-run transaction list: exactly one CREATE with the intended deployer, zero value, the configured
bridged ZK proxy, and the intended L1 governance token. No deployment command is enabled at present.

## Upgrade payloads in tests

[`GenerateBridgedZkMigrationUpgradeCalldataMainnet`](./GenerateBridgedZkMigrationUpgradeCalldataMainnet.s.sol)
and [`GenerateBridgedZkMigrationUpgradeCalldataSepolia`](./GenerateBridgedZkMigrationUpgradeCalldataSepolia.s.sol)
validate an already-deployed implementation and generate governance calldata without broadcasting.
Their test-visible outputs contain the validated implementation code hash and these ordered, zero-value calls:

1. `roleGrantTarget` / `roleGrantCalldata`: call `grantRole(MINTER_ROLE, bridgedZkProxy)` on the L1 token.
   The caller is `roleGrantSender`, which is checked to hold the token's `roleGrantAdminRole`.
   Grant the role to the **proxy**, never the implementation, and confirm `hasRole` before activating migration.
2. `beaconUpgradeTarget` / `beaconUpgradeCalldata`: call `upgradeTo(implementation)` on the shared beacon
   through `beaconOwner`'s governance process. If one authorized executor controls both operations,
   include them in that order in its batch. Otherwise finalize the role grant first.

The Mainnet owner is the ProtocolUpgradeHandler. These payloads are the leaf calls to include in the
approved protocol upgrade, not transactions an ordinary deployment account can send. Submission,
approval, proof generation, and timelock execution belong to the existing governance process.
Verify the L1 token's identity and review how governance will execute calls from `roleGrantSender`.
Immediately before governance execution, recheck the administrator's role membership, expected beacon
implementation, new implementation code hash, and minter grant. Checks made during calldata generation are not
embedded in the `upgradeTo` calldata and do not protect against state changes while an upgrade is
awaiting approval.
Sepolia's owner is also a contract, but its current proxy implementation differs from Mainnet's; do not
assume identical governance entrypoints. The script reads the actual owner rather than assuming one.

This beacon serves other bridged tokens too. Only the configured ZK proxy may migrate; regression tests
also exercise another proxy on the same beacon. After execution verify the beacon implementation,
proxy immutables, minter role, and preserved token metadata, supply, balances, and allowances.

## Fork integration tests

```sh
yarn test:bridge-migration-fork
```

Export `MAINNET_RPC_URL` and `SEPOLIA_RPC_URL` before running this command. The normal
`test:foundry` and `coverage:foundry` commands exclude this suite so they do not require these RPCs.
The equivalent direct invocation is
`forge test --match-path '**/BridgedZkMigrationUpgrade.integration.t.sol' -vv`.

The suite forks each named network at its pinned block, executes the real deployment and calldata generation
concretes, and applies their calldata as the authorized token administrator and beacon owner. This
verifies the upgrade payloads and token behavior; it does not simulate upstream protocol-governance
approval or timelocks.

**Temporary L1 token dependency:** the tests CREATE an implementation from the checked-in
`test/fixtures/L1ZkTokenFixture.sol`, then deploy a transparent proxy with atomic initialization. This
uses the actual token runtime rather than a token mock. It is a test fixture, not a production token
deployment script. Once the actual `L1ZkToken` deployment is available, replace the fixture helper with
the real token deployment script or deployed proxy address. For an already-deployed token:

- Advance the fork pins past its deployment and recheck the beacon configuration.
- Update both the setup role check and the grant helper to use its real role administrator.
- Capture initial supplies and balances, then assert migration deltas instead of assuming zero supply.
- Ensure the missing-permission case starts without the bridged proxy's minter role, revoking it on the
  fork through its administrator if needed.

Preserve the migration and rollback properties when updating those assumptions. The production
migration concretes already accept the real proxy through the network-specific L1 token input.
