// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeBuilder} from "./utils/MerkleTreeBuilder.sol";

contract TimeLockMerkleDropH21FuzzTest is DropFixture {
    uint256 internal constant MAX_TIME = type(uint64).max;

    // ───────────────────────────────── time ─────────────────────────────────

    function testFuzz_isWindowOpen_matchesTheHalfOpenInterval(uint256 time) public {
        time = bound(time, 0, MAX_TIME);
        vm.warp(time);
        assertEq(drop.isWindowOpen(), time >= UNLOCK_AT && time < EXPIRES_AT);
    }

    function testFuzz_constructor_neverRevertsOnTime(uint256 time) public {
        time = bound(time, 0, MAX_TIME);
        vm.warp(time);
        TimeLockMerkleDropH21 fresh = new TimeLockMerkleDropH21();
        assertEq(fresh.MERKLE_ROOT(), REAL_ROOT);
        assertEq(fresh.EXPIRES_AT() - fresh.UNLOCK_AT(), 86_400);
        assertEq(address(fresh).code, address(drop).code, "deployment depends on time");
    }

    function testFuzz_claim_alwaysRevertsBeforeUnlock(
        uint256 time,
        uint256 index,
        uint256 position,
        bytes32 leaf,
        bytes32[] memory proof,
        address caller
    ) public {
        time = bound(time, 0, UNLOCK_AT - 1);
        position = bound(position, 0, TREE_SIZE - 1);
        vm.warp(time);

        // Arbitrary input on the production contract.
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        drop.claim(index, leaf, proof);

        // A proof that is valid, on the test tree.
        bytes32[] memory valid = _proof(position);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        vault.claim(index, leaves[position], valid);

        _assertUnclaimed(drop, index);
        _assertUnclaimed(vault, index);
    }

    function testFuzz_claim_alwaysRevertsFromExpiryOn(
        uint256 time,
        uint256 index,
        uint256 position,
        bytes32 leaf,
        bytes32[] memory proof,
        address caller
    ) public {
        time = bound(time, EXPIRES_AT, MAX_TIME);
        position = bound(position, 0, TREE_SIZE - 1);
        vm.warp(time);

        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        drop.claim(index, leaf, proof);

        bytes32[] memory valid = _proof(position);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        vault.claim(index, leaves[position], valid);

        _assertUnclaimed(drop, index);
        _assertUnclaimed(vault, index);
    }

    // ───────────────────────────────── claims ─────────────────────────────────

    /// @dev Any leaf of any tree of 1 to 33 leaves, at any index, by any caller, at any second of the
    /// window: recorded once, with the event, without moving ETH; the second attempt reverts.
    function testFuzz_claim_succeedsOnceAnywhereInTheWindow(
        uint256 time,
        uint256 index,
        uint256 seed,
        uint256 count,
        uint256 position,
        address caller
    ) public {
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        (TimeLockMerkleDropH21 target, bytes32 leaf, bytes32[] memory proof) = _randomTreeVault(seed, count, position);
        vm.assume(caller != address(target));
        vm.deal(address(target), seed % 10 ether);
        vm.deal(caller, 1 ether);

        vm.warp(time);
        assertTrue(target.verifyLeaf(leaf, proof));

        vm.expectEmit(true, true, true, true, address(target));
        emit TimeLockMerkleDropH21.DropClaimed(DROP_HOUR, index, caller, leaf, uint64(time));
        vm.prank(caller);
        target.claim(index, leaf, proof);

        _assertClaimed(target, index, caller, leaf, time);
        assertEq(target.totalSupply(), 0);
        assertEq(address(target).balance, seed % 10 ether, "claim moved ETH");
        assertEq(caller.balance, 1 ether, "claim paid or charged the caller");

        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        target.claim(index, leaf, proof);
    }

    function testFuzz_claim_duplicateIndexRevertsWhoeverAsksAndWhenever(
        uint256 firstTime,
        uint256 secondTime,
        uint256 index,
        uint256 firstPosition,
        address firstCaller,
        address secondCaller
    ) public {
        firstTime = bound(firstTime, UNLOCK_AT, EXPIRES_AT - 1);
        secondTime = bound(secondTime, firstTime, EXPIRES_AT - 1);
        uint256 secondPosition = (firstPosition >> 128) % TREE_SIZE;
        firstPosition = firstPosition % TREE_SIZE;

        vm.warp(firstTime);
        vm.prank(firstCaller);
        vault.claim(index, leaves[firstPosition], _proof(firstPosition));

        vm.warp(secondTime);
        bytes32[] memory secondProof = _proof(secondPosition);
        vm.prank(secondCaller);
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        vault.claim(index, leaves[secondPosition], secondProof);

        _assertClaimed(vault, index, firstCaller, leaves[firstPosition], firstTime);
    }

    function testFuzz_claim_marksOnlyTheClaimedIndex(uint256 claimed, uint256 other, uint256 time) public {
        vm.assume(claimed != other);
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(time);
        bytes32[] memory proof = _proof(0);

        vault.claim(claimed, leaves[0], proof);
        _assertClaimed(vault, claimed, address(this), leaves[0], time);
        _assertUnclaimed(vault, other);
        // Same bit position in another word, and the neighbouring bits in the same word.
        _assertUnclaimed(vault, claimed ^ (1 << 8));
        _assertUnclaimed(vault, claimed ^ 1);
        _assertUnclaimed(vault, claimed ^ 0x80);

        // The other index is still free to be claimed afterwards.
        vault.claim(other, leaves[0], proof);
        assertTrue(vault.isClaimed(other));
        assertTrue(vault.isClaimed(claimed));
    }

    /// @dev Flipping any single bit of the leaf, or of any element of the proof, breaks the claim.
    function testFuzz_claim_tamperedLeafOrProofReverts(
        uint256 seed,
        uint256 count,
        uint256 position,
        uint256 element,
        uint8 bit
    ) public {
        (TimeLockMerkleDropH21 target, bytes32 leaf, bytes32[] memory proof) = _randomTreeVault(seed, count, position);
        vm.warp(UNLOCK_AT);

        element = bound(element, 0, proof.length);
        if (element == proof.length) {
            leaf ^= bytes32(uint256(1) << bit);
        } else {
            proof[element] ^= bytes32(uint256(1) << bit);
        }

        assertFalse(target.verifyLeaf(leaf, proof));
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        target.claim(seed, leaf, proof);
        _assertUnclaimed(target, seed);
    }

    /// @dev On the production contract, with the production root: claim succeeds exactly when
    /// OpenZeppelin's MerkleProof.verify accepts, and reverts InvalidProof otherwise.
    function testFuzz_claim_productionRoot_followsMerkleProofVerify(
        uint256 time,
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof,
        bool useRootAsLeaf
    ) public {
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        if (useRootAsLeaf) {
            leaf = REAL_ROOT;
            proof = new bytes32[](0);
        }
        vm.warp(time);

        bool expected = MerkleProof.verify(proof, REAL_ROOT, leaf);
        if (useRootAsLeaf) assertTrue(expected, "the root with an empty proof did not verify");
        assertEq(drop.verifyLeaf(leaf, proof), expected);

        if (expected) {
            drop.claim(index, leaf, proof);
            _assertClaimed(drop, index, address(this), leaf, time);
        } else {
            vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
            drop.claim(index, leaf, proof);
            _assertUnclaimed(drop, index);
        }
    }

    function testFuzz_verifyLeaf_agreesWithOpenZeppelin(bytes32 leaf, bytes32[] memory proof, uint256 time) public {
        vm.warp(bound(time, 0, MAX_TIME));
        assertEq(drop.verifyLeaf(leaf, proof), MerkleProof.verify(proof, REAL_ROOT, leaf));
        assertEq(vault.verifyLeaf(leaf, proof), MerkleProof.verify(proof, testRoot, leaf));
    }

    // ───────────────────────────────── helpers ─────────────────────────────────

    /// @dev A vault whose root is that of a tree of 1 to 33 leaves derived from `seed`, with one of its
    /// leaves and the proof for it.
    function _randomTreeVault(uint256 seed, uint256 count, uint256 position)
        internal
        returns (TimeLockMerkleDropH21 target, bytes32 leaf, bytes32[] memory proof)
    {
        count = bound(count, 1, 33);
        position = bound(position, 0, count - 1);
        bytes32[] memory tree = _randomLeaves(seed, count);
        bytes32 root;
        (root, proof) = MerkleTreeBuilder.build(tree, position);
        leaf = tree[position];
        target = _deployWithRoot(root);
    }

    // ───────────────────────────────── sweep ─────────────────────────────────

    function testFuzz_sweep_onlyOwnerAndOnlyFromExpiryOn(address caller, uint256 time, uint96 amount, uint256 salt)
        public
    {
        time = bound(time, 0, MAX_TIME);
        address payable to = payable(address(uint160(uint256(keccak256(abi.encode("tlmd21.recipient", salt))))));
        vm.deal(address(drop), amount);
        vm.warp(time);

        if (caller != OWNER) {
            vm.prank(caller);
            vm.expectRevert(TimeLockMerkleDropH21.NotOwner.selector);
            drop.sweepAfterExpiry(to);
            assertEq(address(drop).balance, amount);
        }

        if (time < EXPIRES_AT) {
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH21.NotYetExpired.selector);
            drop.sweepAfterExpiry(to);
            assertEq(address(drop).balance, amount);
            assertEq(to.balance, 0);
        } else {
            vm.expectEmit(true, true, true, true, address(drop));
            emit TimeLockMerkleDropH21.SweptAfterExpiry(to, amount);
            vm.prank(OWNER);
            drop.sweepAfterExpiry(to);
            assertEq(address(drop).balance, 0);
            assertEq(to.balance, amount);
        }
    }
}
