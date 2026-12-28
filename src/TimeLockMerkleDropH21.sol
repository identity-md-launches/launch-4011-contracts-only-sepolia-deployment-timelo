// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @title TimeLockMerkleDropH21 (TLMD21)
/// @notice Hour 21 of 24 of the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 21 — Base32 Purity: Zero, One, Eight, Nine Excluded by Law".
/// @dev A non-token claim vault. A claim records who presented a node of the Merkle tree, for which
/// index, and when; it mints nothing, moves nothing and charges nothing. Every parameter is a
/// compile-time constant: there is no constructor argument, proxy, pause switch, setter or upgrade
/// path. The only privileged action is `sweepAfterExpiry`, which lets `OWNER` move whatever native ETH
/// the vault holds once the claim window has closed.
///
/// What the contract does NOT check (see README, "Assumptions"): `leaf` is an opaque value chosen by
/// the caller and is bound neither to `index` nor to `msg.sender`. Any node of the tree with a proof to
/// `MERKLE_ROOT` verifies, including the root itself with an empty proof.
contract TimeLockMerkleDropH21 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    /// @dev One record per claimed index; `claimant` and `claimedAt` share a storage slot.
    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @notice Name of this drop. It is a label, not an ERC-20 name: the vault has no token.
    string public constant name = "TimeLockMerkleDropH21";

    /// @notice Symbol of this drop. It is a label, not an ERC-20 symbol: the vault has no token.
    string public constant symbol = "TLMD21";

    /// @notice Hour of the 24-hour series this drop belongs to.
    uint8 public constant DROP_HOUR = 21;

    /// @notice First second at which `claim` succeeds: 2026-12-31T14:00:00Z.
    uint256 public constant UNLOCK_AT = 1_798_725_600;

    /// @notice First second at which `claim` no longer succeeds: 2027-01-01T14:00:00Z.
    /// The window is [UNLOCK_AT, EXPIRES_AT), exactly 86,400 seconds.
    uint256 public constant EXPIRES_AT = 1_798_812_000;

    /// @notice Root of the Merkle tree whose nodes can be claimed.
    bytes32 public constant MERKLE_ROOT = 0xc1cdb32978d33508c15b2352167019219ef1c07ddf88d7553c666f1390daa47f;

    /// @notice The only account allowed to call `sweepAfterExpiry`. Fixed for the life of the contract.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    /// @dev Packed bitmap of claimed indexes: 256 indexes per storage slot.
    BitMaps.BitMap private _claimed;

    /// @dev Claim details by index.
    mapping(uint256 index => ClaimRecord) private _records;

    /// @notice A claim was recorded.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Native ETH was received by the vault.
    event Funded(address indexed from, uint256 amount);

    /// @notice The owner swept the vault's native ETH balance after expiry.
    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @notice `claim` was called before `UNLOCK_AT`.
    error NotYetUnlocked();

    /// @notice `claim` was called at or after `EXPIRES_AT`.
    error DropExpired();

    /// @notice `claim` was called for an index that already has a record.
    error AlreadyClaimed();

    /// @notice The proof does not lead from `leaf` to `MERKLE_ROOT`.
    error InvalidProof();

    /// @notice `sweepAfterExpiry` was called by an account other than `OWNER`.
    error NotOwner();

    /// @notice `sweepAfterExpiry` was called before `EXPIRES_AT`.
    error NotYetExpired();

    /// @notice `sweepAfterExpiry` was given the zero address as recipient.
    error ZeroRecipient();

    /// @notice The recipient of `sweepAfterExpiry` refused the ETH.
    error SweepFailed();

    /// @notice Accepts optional native ETH. It is not paid out by claims; only `sweepAfterExpiry` moves it.
    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }

    /// @notice Records a claim of `leaf` at `index` for the caller.
    /// @dev Checks run in this order: unlock time, expiry, duplicate index, proof.
    /// @param index Slot to record the claim in. Each index can be claimed once.
    /// @param leaf Node of the Merkle tree being claimed.
    /// @param proof Sibling hashes from `leaf` up to `MERKLE_ROOT` (OpenZeppelin sorted-pair hashing).
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (_claimed.get(index)) revert AlreadyClaimed();
        if (!MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // block.timestamp < EXPIRES_AT here, so it fits in 64 bits.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the vault's whole native ETH balance to `to`. Owner only, and only once the claim
    /// window has closed (`block.timestamp >= EXPIRES_AT`). Succeeds with an amount of zero when the
    /// vault is empty.
    /// @param to Recipient of the balance.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0)) revert ZeroRecipient();

        uint256 amount = address(this).balance;
        emit SweptAfterExpiry(to, amount);

        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
    }

    /// @notice The account allowed to call `sweepAfterExpiry`.
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice Always zero: this vault has no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice Whether `claim` is open at the current block time.
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) external view returns (bool) {
        return _claimed.get(index);
    }

    /// @notice The record stored for `index`; all zero while the index is unclaimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `proof` leads from `leaf` to `MERKLE_ROOT`. Independent of time and of claims.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
