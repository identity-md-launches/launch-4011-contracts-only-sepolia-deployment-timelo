# TimeLockMerkleDropH21 (TLMD21)

Hour 21 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 21 — Base32 Purity: Zero, One, Eight, Nine Excluded by Law".

One standalone contract, `src/TimeLockMerkleDropH21.sol`, for a contracts-only launch on Sepolia
(chain id 11155111). It is a time-locked Merkle claim vault with no token: a claim records who
presented a node of the Merkle tree, at which index and when. It mints nothing, pays nothing and
charges nothing. It cannot be paused, upgraded or reconfigured.

## Deployment parameters

The constructor takes no arguments, reads nothing from the chain and never looks at `block.timestamp`,
so it cannot revert on the time of deployment. Everything is a compile-time constant.

| Constant | Value | Meaning |
| --- | --- | --- |
| `name` | `TimeLockMerkleDropH21` | label (not an ERC-20 name) |
| `symbol` | `TLMD21` | label (not an ERC-20 symbol) |
| `totalSupply()` | `0` | always; there is no token |
| `DROP_HOUR` | `21` | hour of the series |
| `UNLOCK_AT` | `1798725600` | 2026-12-31T14:00:00Z, first second a claim succeeds |
| `EXPIRES_AT` | `1798812000` | 2027-01-01T14:00:00Z, first second a claim no longer succeeds |
| window | `86400` s | `[UNLOCK_AT, EXPIRES_AT)`, exactly 24 hours |
| `MERKLE_ROOT` | `0xc1cdb32978d33508c15b2352167019219ef1c07ddf88d7553c666f1390daa47f` | root of the claimable tree |
| `OWNER` / `owner()` | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` | the launch's owner; may sweep ETH after expiry |

- Contract name for the launch manifest: `TimeLockMerkleDropH21` (21 characters), `constructorArgs: []`.
- Runtime size 2,480 bytes. No `DELEGATECALL`, `CALLCODE` or `SELFDESTRUCT`; no linked library (every
  OpenZeppelin function used is internal).
- The owner is a constant because the brief asks for zero constructor arguments. It is the owner
  this launch was given, not the deployer: `msg.sender` and `tx.origin` at deployment get nothing.

## Interface

| Function | Behaviour |
| --- | --- |
| `claim(uint256 index, bytes32 leaf, bytes32[] proof)` | Reverts `NotYetUnlocked` if `block.timestamp < UNLOCK_AT`; else `DropExpired` if `block.timestamp >= EXPIRES_AT`; else `AlreadyClaimed` if `index` is taken; else `InvalidProof` if `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false. Otherwise sets the bit for `index` in a packed bitmap, stores `msg.sender`, `leaf` and `uint64(block.timestamp)`, and emits `DropClaimed`. Not payable. |
| `sweepAfterExpiry(address payable to)` | Owner only (`NotOwner`), only when `block.timestamp >= EXPIRES_AT` (`NotYetExpired`), `to` not zero (`ZeroRecipient`). Sends the whole native ETH balance to `to`, emits `SweptAfterExpiry`, reverts `SweepFailed` if `to` refuses. `nonReentrant` (OpenZeppelin `ReentrancyGuard`). Succeeds with amount 0 on an empty vault and can be called again if ETH arrives later. |
| `receive()` | Accepts native ETH and emits `Funded`. |
| `isWindowOpen()` | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT` |
| `isClaimed(uint256 index)` | whether `index` has a record |
| `claimRecord(uint256 index)` | `(address claimant, bytes32 leaf, uint64 claimedAt)`, all zero while unclaimed |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`; independent of time and claims |
| `symbol()`, `name()`, `totalSupply()`, `owner()` | constants above |

Events: `DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt)`,
`Funded(address indexed from, uint256 amount)`, `SweptAfterExpiry(address indexed to, uint256 amount)`.

All errors are parameterless: `NotYetUnlocked`, `DropExpired`, `AlreadyClaimed`, `InvalidProof`,
`NotOwner`, `NotYetExpired`, `ZeroRecipient`, `SweepFailed`.

Proofs use OpenZeppelin's standard hashing: each step is `keccak256` of the two 32-byte nodes in
ascending order (the format `@openzeppelin/merkle-tree` and `merkletreejs` with `sortPairs` produce).

## Assumptions

These follow from the interface the brief specifies. They are pinned by tests so that a change to any
of them is noticed, and they matter to anyone who reads the claim records.

1. **The leaf is opaque and bound to nothing.** The contract does not compute the leaf from `index`
   or from the caller. Whoever knows a leaf and its proof can record it, at any free index, as
   themselves. A claim transaction in the public mempool shows both, so it can be copied and
   front-run, and the same leaf can be recorded at several indexes.
2. **Any node of the tree verifies, including the root.** `MerkleProof.verify` accepts an inner node
   with the rest of its path, and it accepts `leaf == MERKLE_ROOT` with an empty proof. The root is
   public, so anyone can record a claim during the window without knowing a real leaf. The contract
   cannot refuse this without knowing the tree's shape: if the tree has a single leaf, the root with
   an empty proof *is* the legitimate claim.
3. **So a record means "this address presented this node at this time", not "this address was
   entitled".** Consumers of `DropClaimed` and `claimRecord` must compare the recorded `leaf` with the
   published leaf set, and decide off chain what an index and a claimant mean.
4. **Indexes are first come, first served** over the whole `uint256` range. An index taken by one
   caller is taken for good; there is no unclaim and no admin override.
5. **Nothing of value moves on a claim.** ETH held by the vault is not a prize. It can only leave
   through `sweepAfterExpiry`.
6. **Time is `block.timestamp`.** A block proposer can shift it by a few seconds, which matters only
   at the two boundaries of the window.
7. **Nothing can be changed after deployment**: not the root, the times, or the owner. A wrong root
   or a lost owner key cannot be repaired; after `EXPIRES_AT` claims are closed permanently.

## Privileges

- `OWNER` can do one thing: after `EXPIRES_AT`, send the vault's ETH to an address of its choice.
  Before that, nobody can move ETH out, the owner included.
- The owner cannot claim on anyone's behalf, block or undo a claim, pause, upgrade, mint or change a
  parameter. There is no ownership transfer and no renounce. If the owner's key is lost, ETH left in
  the vault stays there.
- ETH sent to the vault, by anyone and for any reason, goes to whoever the owner names after expiry.

## Operational responsibilities

Requester / owner:

- Before the launch, confirm that `MERKLE_ROOT` is the root of the tree you built with sorted-pair
  keccak256 hashing, and that `verifyLeaf` will accept your proofs (it can be called at any time
  after deployment, before the window opens).
- Publish leaves and proofs to claimants in time for the window, 2026-12-31T14:00:00Z to
  2027-01-01T13:59:59Z inclusive.
- Read assumptions 1 to 3 and filter claim records against your leaf set.
- Funding the vault is optional and changes nothing for claimants. After expiry, call
  `sweepAfterExpiry(to)` from the owner account to recover any balance; `to` must accept ETH.

Launch (IdentityMD factory):

- Deploys the built bytecode with no constructor arguments and zero value, and verifies the source
  on the explorer. Deploying after `EXPIRES_AT` succeeds but yields a vault no claim can enter.

### After launch

Nothing to configure: the contract has no setter.

## Build and test

```
forge build
FOUNDRY_FUZZ_SEED=0x42b31608c692700596375f4e9cb4f772d5004a36d064637c5f21a2eb9f4ef8b8 forge test
forge fmt --check
```

- `foundry.toml` pins `solc = "0.8.26"`, `evm_version = "cancun"`, optimizer on with 200 runs and
  `bytecode_hash = "none"`. No `ffi`, no file-system permission, no environment variable.
- **Compiler version.** The brief asks for a Solidity 0.8.24 contract and the launch toolchain builds
  with 0.8.26. The source is written for both: its pragma is `^0.8.24`, it uses nothing newer than
  0.8.24, and `forge build src --use 0.8.24` compiles it. The bytecode that launches is the 0.8.26
  build, since that is the compiler `foundry.toml` pins.
- Dependencies are vendored as ordinary files under `lib/` (no submodule): forge-std v1.9.7
  (`77041d2c`, `src/` only) and OpenZeppelin Contracts v5.4.0 (`c64a1edb`, `contracts/` without
  `mocks/`).

Tests (`test/`):

| File | What it covers |
| --- | --- |
| `TimeLockMerkleDropH21.t.sol` | constants; constructor at any time; revert at `UNLOCK_AT - 1`; claim at `UNLOCK_AT` and at `EXPIRES_AT - 1`; revert at `EXPIRES_AT`; duplicates; order of the checks; bad proofs; bitmap and record storage layout; no ETH movement on claim; funding; every branch of `sweepAfterExpiry`, including a reentering owner and a refusing recipient; absence of other admin functions |
| `TimeLockMerkleDropH21.fuzz.t.sol` | the same properties over random times, indexes, callers, trees of 1 to 33 leaves, tampered proofs and sweep callers |
| `TimeLockMerkleDropH21.invariant.t.sol` | a handler moves time across the window while claiming, funding and sweeping; a claim must succeed exactly when the rules allow, records never change, and ETH leaves only through the owner after expiry |
| `DeployTimeLockMerkleDropH21.t.sol` | the deploy function, bare init code without arguments, and that the owner never depends on the deployer |

How valid proofs are tested: leaves of the production tree are known only to the requester. The tests
therefore use two instances. `drop` is the contract exactly as deployed; against it the tests present
invalid proofs and the root with an empty proof. `vault` is the same deployed runtime bytecode with
the 32 bytes of the production root replaced by the root of a tree built in the test
(`test/utils/DropFixture.sol`), so multi-leaf proofs run against the code that ships.

`script/DeployTimeLockMerkleDropH21.s.sol` is a rehearsal script (`forge script` simulates it without
`--broadcast`). The launch itself is made by the factory, not by this script.

## Review status

Passing tests are not an audit. Slither was not available here and was not run. `forge lint` reports
warnings that were reviewed and left as they are: comparisons against `block.timestamp` (the
feature), the `uint64` cast of a timestamp that is below `EXPIRES_AT` at that point, and two
reentrancy notes on functions where the event is emitted before the only external call and the call
is behind `nonReentrant`. The vault holds no user funds unless someone chooses to send it ETH.
