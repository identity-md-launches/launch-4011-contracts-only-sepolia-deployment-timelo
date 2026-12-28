// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";

contract TimeLockMerkleDropH21LifecycleTest is DropFixture {
    function setUp() public override {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);

        // ETH can be sent to the future address before the factory deploys the zero-argument code.
        bytes32 salt = keccak256("TLMD21 prefunded deployment");
        address predicted =
            vm.computeCreate2Address(salt, keccak256(type(TimeLockMerkleDropH21).creationCode), address(this));
        vm.deal(predicted, 1 wei);
        drop = new TimeLockMerkleDropH21{salt: salt}();
        assertEq(address(drop), predicted);
        assertEq(address(drop).balance, 1 wei);
        assertEq(drop.owner(), OWNER);
    }

    function test_prefundingStaysLockedThroughLastClaimThenOnlyOwnerCanRecoverIt() public {
        address payable recipient = payable(_claimant(1));
        bytes32[] memory empty = new bytes32[](0);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        drop.claim(255, REAL_ROOT, empty);
        _assertUnclaimed(drop, 255);

        vm.warp(UNLOCK_AT);
        _claimAndCheckLog(255, _claimant(0), UNLOCK_AT);

        vm.warp(EXPIRES_AT - 1);
        _claimAndCheckLog(256, recipient, EXPIRES_AT - 1);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetExpired.selector);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 1 wei);
        assertEq(recipient.balance, 0);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        drop.claim(257, REAL_ROOT, empty);
        _assertUnclaimed(drop, 257);

        // The deploying contract cannot use the owner's transaction origin as authorization.
        vm.prank(address(this), OWNER);
        vm.expectRevert(TimeLockMerkleDropH21.NotOwner.selector);
        drop.sweepAfterExpiry(recipient);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _assertClaimed(drop, 255, _claimant(0), REAL_ROOT, UNLOCK_AT);
        _assertClaimed(drop, 256, recipient, REAL_ROOT, EXPIRES_AT - 1);
    }

    function test_zeroLeafWithRepeatedSiblingIsStillRecordedOnce() public {
        // Build a separate tree over [0, 0, max] without using the proof builder or verifier.
        bytes32 zeroPair = keccak256(abi.encode(bytes32(0), bytes32(0)));
        bytes32 last = bytes32(type(uint256).max);
        TimeLockMerkleDropH21 tree = _deployWithRoot(keccak256(abi.encode(zeroPair, last)));
        bytes32[] memory proof = new bytes32[](2);
        proof[0] = bytes32(0);
        proof[1] = last;
        assertTrue(tree.verifyLeaf(bytes32(0), proof));
        assertFalse(drop.verifyLeaf(bytes32(0), proof));

        vm.warp(UNLOCK_AT);
        (proof[0], proof[1]) = (proof[1], proof[0]);
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        tree.claim(0, bytes32(0), proof);
        _assertUnclaimed(tree, 0);

        (proof[0], proof[1]) = (proof[1], proof[0]);
        vm.prank(_claimant(0));
        tree.claim(0, bytes32(0), proof);
        vm.prank(_claimant(1));
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        tree.claim(0, bytes32(0), proof);
        _assertClaimed(tree, 0, _claimant(0), bytes32(0), UNLOCK_AT);
    }

    /// @dev Exercise pairs that differ in one bit, from adjacent flags to distant bitmap words.
    function testFuzz_claimOneBitApart_preservesBothRecords(uint256 index, uint8 bit, uint256 time) public {
        uint256 other = index ^ (uint256(1) << bit);
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 2);
        vm.warp(time);
        _claimAndCheckLog(index, _claimant(0), time);
        _assertUnclaimed(drop, other);

        // Appending a sibling to the valid empty path must invalidate it.
        bytes32[] memory extra = new bytes32[](1);
        extra[0] = REAL_ROOT;
        assertFalse(drop.verifyLeaf(REAL_ROOT, extra));
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        drop.claim(other, REAL_ROOT, extra);
        _assertUnclaimed(drop, other);

        vm.warp(time + 1);
        _claimAndCheckLog(other, _claimant(1), time + 1);
        vm.prank(_claimant(1));
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        drop.claim(index, REAL_ROOT, extra);
        _assertClaimed(drop, index, _claimant(0), REAL_ROOT, time);
        _assertClaimed(drop, other, _claimant(1), REAL_ROOT, time + 1);
        assertEq(address(drop).balance, 1 wei);
        assertEq(drop.totalSupply(), 0);
    }

    /// @dev Check the wire format independently of the event declaration in the implementation.
    function _claimAndCheckLog(uint256 index, address claimant, uint256 time) private {
        vm.recordLogs();
        vm.prank(claimant, OWNER);
        drop.claim(index, REAL_ROOT, new bytes32[](0));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "expected exactly one claim event");
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(21)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(claimant))));
        assertEq(logs[0].data, abi.encode(REAL_ROOT, uint64(time)));
    }
}
