# Bridged ZK migration deployment

These scripts deploy `BridgedStandardErc20V2` and generate the governance calldata to activate it.
Opted-in dry runs and fork tests execute the same deployment path as an authorized broadcast.
Use Ethereum Foundry (`forge`) for these L1 scripts.
The implementation is configured by constructor immutables. Its initializers are disabled, and the
existing bridged token must **not** be initialized or have its metadata reinitialized during this upgrade.

After activation, ZK bridge mints issue L1 governance tokens directly. Existing legacy balances can
be exchanged through `migrateBalance`. Bridge burns still consume legacy tokens, so holders with
only governance tokens cannot bridge those balances back through the legacy bridge.

## Configuration

[`BridgeMigrationMainnet.s.sol`](./BridgeMigrationMainnet.s.sol) and
[`BridgeMigrationSepolia.s.sol`](./BridgeMigrationSepolia.s.sol) contain the deploy entrypoints and
define the network parameters shared by deployment, calldata generation, and fork tests. The addresses
and fork blocks are constants in [`contracts/common/Config.sol`](../../contracts/common/Config.sol).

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

Supply the exported environment variables for the step you are running. `.env.example` documents
their names.

- `MAINNET_RPC_URL` and `SEPOLIA_RPC_URL` supply archive-capable Ethereum RPCs for the Foundry aliases.
- `MAINNET_L1_ZK_TOKEN` or `SEPOLIA_L1_ZK_TOKEN` supplies the initialized L1 governance-token proxy
  to both scripts.
- `MAINNET_MINTER_ROLE_ADMIN` or `SEPOLIA_MINTER_ROLE_ADMIN` supplies the nonzero address that will
  execute the minter-role grant. The calldata generator checks that it holds the role returned by
  `getRoleAdmin(MINTER_ROLE)`.
- `MAINNET_BRIDGE_MIGRATION_IMPLEMENTATION` or `SEPOLIA_BRIDGE_MIGRATION_IMPLEMENTATION` supplies the
  deployed implementation address to the calldata generator.

Both scripts reject a wrong chain before reading environment inputs and check L1 token initialization.
Deployment uses the configured bridged token and the supplied L1 token. The `BridgedStandardErc20V2`
constructor checks that both token addresses have code, are distinct, and report matching decimals.

Calldata generation checks the configured beacon's code, proxy wiring, owner, and expected old
implementation. An unexpected old implementation aborts the run. Review that change before updating
the network configuration. The generator also compares the supplied implementation's runtime bytecode
with this checkout's compiled migration, including its immutable token addresses. A forwarding proxy or another
build is rejected even if it exposes the expected getters. Generate calldata with the same checkout and
compiler settings used for deployment. Its reference implementation exists only in the simulation
and is never broadcast or included in the governance calls.

## Deployment broadcast gate

The deploy script validates its inputs, then uses `vm.broadcast()` for the single implementation
CREATE. `forge script` requires `BRIDGE_MIGRATION_ALLOW_BROADCAST=true` before recording that
transaction, including previews. Foundry's `--resume` can submit saved preview transactions without
invoking the script or rechecking the gate. Fork tests exercise the same CREATE in the test EVM.

Preview with the opt-in set and omit `--broadcast`. Review the intended deployer, zero value,
bridged ZK proxy, and L1 governance token in the preview. Add `--broadcast` only after deployment
is authorized.

## Upgrade payloads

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

## Local withdrawal integration tests

From the repository root, run:

```sh
cd l1-contracts
forge test --match-path '**/EraEthereumWithdrawals.integration.t.sol' -vv
```

The local suite runs production bridge contracts for Ethereum and Era in one EVM, switching chain IDs
only when delivering messages. Its messenger records the actual Era withdrawal payload, and its test
chain records the actual Bridgehub return request. The helpers deliver those bytes to the real receiving
router and vault; they do not mint tokens or simulate recipient payouts. The v0.31.2 setup uses the real
L1 and L2 asset trackers and initializes the Era contracts through their production `initL2` entrypoints.
The real `L1MessageRoot` verifies locally constructed Merkle proofs, including rejection of a corrupted
proof. Operator submission of batch roots and message delivery are emulated; this suite does not verify
rollup execution, rollup proving, or Gateway settlement.

The tests cover direct ZK payouts into `L1ZkToken`, ordinary non-ZK minting through the same upgraded
beacon, rejection of non-ZK balance migration, and return of both existing legacy ZK and non-ZK balances
to their original Era tokens. They also check that governance-only holders cannot return the original
Era-ZK asset, failed governance mints can be retried after permission is granted, and finalized withdrawals
cannot be replayed. Legacy balances and their Era escrow backing are created through real pre-upgrade
withdrawals rather than injected into storage.

The migration regressions cover partial conversion followed by withdrawal and return of the remaining
legacy tokens, and full conversion to zero legacy supply followed by another withdrawal. They verify
that conversion leaves both trackers and Era escrow unchanged, and that subsequent transfers update
tracked balances and escrow by the transferred amount. Failed governance minting and invalid proofs
leave the withdrawal unclaimed and L1 accounting unchanged, allowing retry. The supply-conservation
assertion is scoped to this fixture, where governance tokens are minted only by conversion or bridge
withdrawals; unrelated governance minting is outside that equation. Legacy ZK must already be registered
with the active L1 tracker before balance migration begins.

This preserves legacy return bridging; it does not prohibit depositing `L1ZkToken` as a separately
registered Ethereum-origin asset. The suite is included in the ordinary `test:foundry` command and
requires no RPC endpoints.

## Fork integration tests

```sh
yarn test:bridge-migration-fork
```

Export `MAINNET_RPC_URL` and `SEPOLIA_RPC_URL` before running this command. The normal
`test:foundry` and `coverage:foundry` commands exclude this suite so they do not require these RPCs.
CI runs the suite in the `test-bridge-migration-fork` job of `l1-contracts-ci.yaml`. For each
network, the job uses the corresponding repository secret (`L1_RPC_URL_MAINNET` or
`L1_RPC_URL_SEPOLIA`) when available and a public archive RPC otherwise.
The equivalent direct invocation is
`forge test --match-path '**/BridgedZkMigrationUpgrade.integration.t.sol' -vv`.

The suite forks each named network at its pinned block, executes the real deployment and calldata generation
concretes, and applies their calldata as the authorized token administrator and beacon owner. This
verifies the upgrade payloads and token behavior; it does not simulate upstream protocol-governance
approval or timelocks. Synthetic withdrawal checks discover the existing vault, router, and nullifier from the
bridged-ZK proxy, require ZK to be registered with the active tracker, and finalize through those deployed
contracts on Mainnet. The Mainnet script suite is pinned to block `26,422,474`, where the v31 tracker is
active, ZK is registered, and the real withdrawal fixture below has an executed batch root but remains
unclaimed. Those synthetic checks mock only the exact `MessageRoot.proveL2MessageInclusionShared`
approval; proof parsing and tracker calls remain real. Synthetic proofs model direct L1 settlement.
Legacy holder funding goes through the real withdrawal path before upgrading, preserving tracker
accounting. A regression then migrates the holder and checks that the next withdrawal increases the L1
tracker balance while reducing the Era balance, without recreating legacy supply. A non-ZK proxy is
registered through the real vault and uses the same upgraded beacon. These checks verify Ethereum payout
wiring; the local suite verifies receipt of return transfers on Era. Both network pins require archive
state access from the supplied RPCs.

The Mainnet script suite also runs a separate **real-proof migration regression** using
[`EraZkWithdrawalV31ProofFixture.sol`](../../test/fixtures/EraZkWithdrawalV31ProofFixture.sol).
The fixture captures the original message and proof for a 43,301.1 ZK withdrawal in Era batch `520171`,
after the v31 marker `519628`. Its batch executed in Ethereum block `26,422,474`, which is the fork pin.
The test upgrades through the generated governance calldata, migrates an existing holder's entire legacy
balance from the pinned state, then finalizes this withdrawal through the deployed MessageRoot,
nullifier, router, vault, and tracker. It checks that migration leaves tracker balances unchanged,
withdrawal credits L1 and debits Era by the withdrawn amount, and legacy supply stays reduced while
governance tokens are minted. A corrupted proof leaves accounting and the claim flag unchanged; the
original proof succeeds once and replay reverts. This case performs no message-inclusion mocks, token
funding, root writes, or storage overrides. It reuses an already-executed rollup batch and does not run
the rollup prover. The test's expected MessageRoot calls observe execution without replacing responses.

Keep this fixture's fork block, message, proof, and root together. Its comments record the Era transaction,
Ethereum execution transaction, block hash, and RPC capture methods. Verify that any replacement batch
is after the v31 marker, has an executed root, and remains unclaimed at its replacement fork pin.

The retained Sepolia snapshot at block `12,005,100` predates the tracker upgrade. It keeps its original
Bridgehub proof boundary and checks recipient balances, token supply, and finalization. The pre-v31 vault
does not update its escrow counter for Era-native withdrawals, so these tests do not assert that counter.
Advance the pin and remove the pre-v31 adapter when Sepolia has the matching protocol deployed.

The separate historical `BridgedZkMigrationUpgradeMainnetLocalUpgrade` case retains the pre-v31
Bridgehub interface and forks block `26,254,874` and replays a real 600,000 ZK withdrawal using
[`EraZkWithdrawalProofFixture.sol`](../../test/fixtures/EraZkWithdrawalProofFixture.sol). It verifies the
original proof through the deployed Bridgehub, rejects a corrupted proof without consuming the withdrawal,
then checks that the recipient's governance balance and total governance supply each increase by the
withdrawal amount exactly once while legacy balances and supply stay unchanged. No proof calls, batch roots,
or withdrawal flags are mocked or overwritten. The fixture records the provenance. The original Ethereum
claim occurred at block `26,255,177`, so the later Mainnet pin cannot replay this withdrawal.
This case directly deploys the migration implementation and grants its proxy the minter role before
upgrading the real beacon. It reuses an already-proven batch and the governance-token fixture below;
the suite does not generate a new rollup proof.

**Temporary L1 token dependency:** the unit and fork tests share the deployment helper in
`test/fixtures/L1ZkTokenFixture.sol`. It creates an implementation with the checked-in token runtime
and atomically initializes a transparent proxy. Once the actual `L1ZkToken` deployment is available,
replace the fixture helper with the real token deployment script or deployed proxy address. An
already-deployed token also requires updates to the fork setup.

- Advance the synthetic Mainnet/Sepolia fork pins past its deployment and recheck the beacon configuration.
- Update both the setup role check and the grant helper to use its real role administrator.
- Capture initial supplies and balances, then assert migration deltas instead of assuming zero supply.
- Ensure the missing-permission case starts without the bridged proxy's minter role, revoking it on the
  fork through its administrator if needed.

Keep the historical-proof snapshot paired with its withdrawal fixture. Deploying the real governance
token from source on that fork can retain block `26,254,874`. If an already-deployed governance token
requires a later snapshot, replace the historical withdrawal message, proof, and fork pin together.
Choose a block after the replacement withdrawal's batch executed and before that withdrawal was claimed;
the current fixture was already claimed at block `26,255,177`.

Preserve the migration and rollback properties when updating those assumptions. The production
migration concretes already accept the real proxy through the network-specific L1 token input.
