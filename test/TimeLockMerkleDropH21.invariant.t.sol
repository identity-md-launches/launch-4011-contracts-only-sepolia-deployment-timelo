// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";

/// @dev Drives the vault through time with claims, funding and sweep attempts, and keeps its own books.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_725_600;
    uint256 internal constant EXPIRES_AT = 1_798_812_000;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH21 public immutable vault;
    bytes32 internal immutable root;
    bytes32[] internal leaves;
    bytes32[][] internal proofs;

    uint256[] public claimedIndexes;
    mapping(uint256 index => bool) public wasClaimed;
    mapping(uint256 index => address) public claimantOf;
    mapping(uint256 index => bytes32) public leafOf;
    mapping(uint256 index => uint256) public timeOf;

    uint256 public funded;
    uint256 public swept;
    uint256 public sweptToStrangers;
    uint256 public unexpectedOutcomes;
    uint256 public sweepsBeforeExpiry;

    address payable public immutable sweepRecipient = payable(address(uint160(uint256(keccak256("tlmd21.sweep")))));

    constructor(TimeLockMerkleDropH21 vault_, bytes32[] memory leaves_, bytes32[][] memory proofs_) {
        vault = vault_;
        root = vault_.MERKLE_ROOT();
        leaves = leaves_;
        proofs = proofs_;
    }

    function claimedCount() external view returns (uint256) {
        return claimedIndexes.length;
    }

    function advance(uint256 step) external {
        vm.warp(block.timestamp + bound(step, 1, 6 hours));
    }

    function claim(uint256 index, uint256 position, address caller) external {
        position = bound(position, 0, leaves.length - 1);
        _claim(index, leaves[position], proofs[position], caller);
    }

    function claimWithArbitraryProof(uint256 index, bytes32 leaf, bytes32[] memory proof, address caller) external {
        _claim(index, leaf, proof, caller);
    }

    /// @dev Predicts the outcome from the rules alone, makes the call, and compares.
    function _claim(uint256 index, bytes32 leaf, bytes32[] memory proof, address caller) internal {
        index = bound(index, 0, 600);
        bool expected = block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT && !wasClaimed[index]
            && MerkleProof.verify(proof, root, leaf);

        vm.prank(caller);
        try vault.claim(index, leaf, proof) {
            if (!expected) ++unexpectedOutcomes;
            wasClaimed[index] = true;
            claimantOf[index] = caller;
            leafOf[index] = leaf;
            timeOf[index] = block.timestamp;
            claimedIndexes.push(index);
        } catch {
            if (expected) ++unexpectedOutcomes;
        }
    }

    function fund(uint256 amount) external {
        amount = bound(amount, 0, 10 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(vault).call{value: amount}("");
        if (ok) funded += amount;
    }

    function sweepAsOwner() external {
        uint256 balance = address(vault).balance;
        vm.prank(OWNER);
        try vault.sweepAfterExpiry(sweepRecipient) {
            if (block.timestamp < EXPIRES_AT) ++sweepsBeforeExpiry;
            swept += balance;
        } catch {}
    }

    function sweepAsStranger(address caller) external {
        if (caller == OWNER) return;
        uint256 balance = address(vault).balance;
        vm.prank(caller);
        try vault.sweepAfterExpiry(payable(caller)) {
            sweptToStrangers += balance + 1;
        } catch {}
    }
}

contract TimeLockMerkleDropH21InvariantTest is DropFixture {
    DropHandler internal handler;

    function setUp() public override {
        super.setUp();
        bytes32[][] memory proofs = new bytes32[][](TREE_SIZE);
        for (uint256 i; i < TREE_SIZE; ++i) {
            proofs[i] = _proof(i);
        }
        handler = new DropHandler(vault, leaves, proofs);
        // Start two hours before unlock; steps of up to six hours carry a run through the window and past expiry.
        vm.warp(UNLOCK_AT - 2 hours);
        targetContract(address(handler));
    }

    /// @dev A claim succeeds exactly when the window is open, the index is free and the proof verifies.
    function invariant_claimsSucceedExactlyWhenTheRulesAllow() public view {
        assertEq(handler.unexpectedOutcomes(), 0, "a claim succeeded or failed against the rules");
    }

    function invariant_recordsNeverChangeOnceWritten() public view {
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndexes(i);
            uint256 time = handler.timeOf(index);
            assertGe(time, UNLOCK_AT);
            assertLt(time, EXPIRES_AT);
            _assertClaimed(vault, index, handler.claimantOf(index), handler.leafOf(index), time);
        }
    }

    function invariant_ethLeavesOnlyThroughTheOwnerAfterExpiry() public view {
        assertEq(handler.sweepsBeforeExpiry(), 0, "owner swept before expiry");
        assertEq(handler.sweptToStrangers(), 0, "someone else swept");
        assertEq(address(vault).balance, handler.funded() - handler.swept(), "balance does not match the books");
        assertEq(handler.sweepRecipient().balance, handler.swept());
    }

    function invariant_thereIsNoToken() public view {
        assertEq(vault.totalSupply(), 0);
    }
}
