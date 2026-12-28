// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeBuilder} from "./utils/MerkleTreeBuilder.sol";

/// @dev Stands in for an owner that is a contract and tries to sweep again while being paid.
contract ReenteringOwner {
    TimeLockMerkleDropH21 public target;
    bytes public innerRevert;
    uint256 public payments;

    function arm(TimeLockMerkleDropH21 target_) external {
        target = target_;
    }

    function sweepToSelf() external {
        target.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        ++payments;
        try target.sweepAfterExpiry(payable(address(this))) {}
        catch (bytes memory reason) {
            innerRevert = reason;
        }
    }
}

/// @dev A recipient that refuses ETH.
contract RejectingRecipient {
    receive() external payable {
        revert("no thanks");
    }
}

contract TimeLockMerkleDropH21Test is DropFixture {
    address internal stranger = makeAddr("stranger");
    address payable internal recipient = payable(makeAddr("recipient"));

    // ───────────────────────────── deployment and constants ─────────────────────────────

    function test_constants_matchTheBrief() public view {
        assertEq(drop.name(), "TimeLockMerkleDropH21");
        assertEq(drop.symbol(), "TLMD21");
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.DROP_HOUR(), 21);
        assertEq(drop.UNLOCK_AT(), 1_798_725_600);
        assertEq(drop.EXPIRES_AT(), 1_798_812_000);
        assertEq(drop.EXPIRES_AT() - drop.UNLOCK_AT(), 86_400, "window is not exactly 24 hours");
        assertEq(drop.MERKLE_ROOT(), 0xc1cdb32978d33508c15b2352167019219ef1c07ddf88d7553c666f1390daa47f);
        assertEq(drop.OWNER(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(drop.owner(), drop.OWNER());
    }

    function test_deployment_startsEmpty() public view {
        assertEq(address(drop).balance, 0);
        _assertUnclaimed(drop, 0);
        _assertUnclaimed(drop, 21);
        _assertUnclaimed(drop, type(uint256).max);
    }

    function test_constructor_succeedsBeforeDuringAndAfterTheWindow() public {
        uint256[6] memory times = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT, type(uint64).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH21 fresh = new TimeLockMerkleDropH21();
            assertEq(fresh.UNLOCK_AT(), UNLOCK_AT);
            assertEq(fresh.isWindowOpen(), times[i] >= UNLOCK_AT && times[i] < EXPIRES_AT);
        }
    }

    function test_totalSupply_staysZeroAfterClaimsAndFunding() public {
        vm.deal(address(this), 1 ether);
        (bool funded,) = address(vault).call{value: 1 ether}("");
        assertTrue(funded);
        vm.warp(UNLOCK_AT);
        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], _proof(0));
        assertEq(vault.totalSupply(), 0);
    }

    function test_noAdminSurfaceBeyondSweep() public {
        string[8] memory absent = [
            "pause()",
            "unpause()",
            "transferOwnership(address)",
            "renounceOwnership()",
            "setMerkleRoot(bytes32)",
            "upgradeTo(address)",
            "mint(address,uint256)",
            "withdraw()"
        ];
        for (uint256 i; i < absent.length; ++i) {
            vm.prank(OWNER);
            (bool ok,) =
                address(drop).call(abi.encodePacked(bytes4(keccak256(bytes(absent[i]))), bytes32(0), bytes32(0)));
            assertFalse(ok, absent[i]);
        }
    }

    // ───────────────────────────────────── window ─────────────────────────────────────

    function test_isWindowOpen_boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(drop.isWindowOpen(), "open before unlock");
        vm.warp(UNLOCK_AT);
        assertTrue(drop.isWindowOpen(), "closed at unlock");
        vm.warp(EXPIRES_AT - 1);
        assertTrue(drop.isWindowOpen(), "closed in the last second");
        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen(), "open at expiry");
        vm.warp(EXPIRES_AT + 365 days);
        assertFalse(drop.isWindowOpen(), "open long after expiry");
    }

    // ───────────────────────────── claim: time lock boundaries ─────────────────────────────

    function test_claim_revertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        bytes32[] memory proof = _proof(2);
        vm.prank(_claimant(2));
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        vault.claim(2, leaves[2], proof);
        _assertUnclaimed(vault, 2);

        // The same proof is accepted one second later, so the time was the only obstacle.
        vm.warp(UNLOCK_AT);
        vm.prank(_claimant(2));
        vault.claim(2, leaves[2], proof);
        _assertClaimed(vault, 2, _claimant(2), leaves[2], UNLOCK_AT);
    }

    function test_claim_succeedsExactlyAtUnlock() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockMerkleDropH21.DropClaimed(DROP_HOUR, 0, _claimant(0), leaves[0], uint64(UNLOCK_AT));
        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], proof);

        _assertClaimed(vault, 0, _claimant(0), leaves[0], UNLOCK_AT);
    }

    function test_claim_succeedsInTheLastSecond() public {
        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory proof = _proof(4);

        vm.expectEmit(true, true, true, true, address(vault));
        emit TimeLockMerkleDropH21.DropClaimed(DROP_HOUR, 4, _claimant(4), leaves[4], uint64(EXPIRES_AT - 1));
        vm.prank(_claimant(4));
        vault.claim(4, leaves[4], proof);

        _assertClaimed(vault, 4, _claimant(4), leaves[4], EXPIRES_AT - 1);
    }

    function test_claim_revertsExactlyAtExpiry() public {
        bytes32[] memory proof = _proof(1);
        vm.warp(EXPIRES_AT);
        vm.prank(_claimant(1));
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        vault.claim(1, leaves[1], proof);
        _assertUnclaimed(vault, 1);

        vm.warp(EXPIRES_AT + 1);
        vm.prank(_claimant(1));
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        vault.claim(1, leaves[1], proof);
        _assertUnclaimed(vault, 1);
    }

    function test_claim_everyLeafOfTheTreeAcrossTheWindow() public {
        for (uint256 i; i < TREE_SIZE; ++i) {
            uint256 time = UNLOCK_AT + (i * 86_399) / (TREE_SIZE - 1);
            vm.warp(time);
            vm.prank(_claimant(i));
            vault.claim(i, leaves[i], _proof(i));
            _assertClaimed(vault, i, _claimant(i), leaves[i], time);
        }
    }

    /// @dev The production contract, untouched. The root with an empty proof is the one input known to
    /// verify against the production root (see README, "Assumptions").
    function test_claim_productionContract_timeLockBoundaries() public {
        bytes32[] memory empty = new bytes32[](0);

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        drop.claim(7, REAL_ROOT, empty);

        vm.warp(UNLOCK_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH21.DropClaimed(DROP_HOUR, 7, stranger, REAL_ROOT, uint64(UNLOCK_AT));
        vm.prank(stranger);
        drop.claim(7, REAL_ROOT, empty);
        _assertClaimed(drop, 7, stranger, REAL_ROOT, UNLOCK_AT);

        vm.warp(EXPIRES_AT - 1);
        vm.prank(stranger);
        drop.claim(8, REAL_ROOT, empty);
        _assertClaimed(drop, 8, stranger, REAL_ROOT, EXPIRES_AT - 1);

        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        drop.claim(8, REAL_ROOT, empty);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        drop.claim(9, REAL_ROOT, empty);
        _assertUnclaimed(drop, 9);
    }

    // ───────────────────────────────── claim: duplicates ─────────────────────────────────

    function test_claim_duplicateReverts_sameCallerSameLeaf() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(3);
        vm.startPrank(_claimant(3));
        vault.claim(3, leaves[3], proof);
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        vault.claim(3, leaves[3], proof);
        vm.stopPrank();
    }

    function test_claim_duplicateReverts_otherCallerOtherLeafLaterTime() public {
        vm.warp(UNLOCK_AT + 10);
        vm.prank(_claimant(3));
        vault.claim(3, leaves[3], _proof(3));

        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory otherProof = _proof(1);
        vm.prank(stranger);
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        vault.claim(3, leaves[1], otherProof);

        // The first record is untouched by the failed attempt.
        _assertClaimed(vault, 3, _claimant(3), leaves[3], UNLOCK_AT + 10);
    }

    // ─────────────────────────────── claim: check precedence ───────────────────────────────

    function test_claim_timeChecksComeBeforeProofAndDuplicateChecks() public {
        bytes32[] memory junk = new bytes32[](1);
        junk[0] = keccak256("junk");

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH21.NotYetUnlocked.selector);
        vault.claim(0, keccak256("not a leaf"), junk);

        vm.warp(UNLOCK_AT);
        vault.claim(0, leaves[0], _proof(0));

        // In the window, a claimed index reports AlreadyClaimed even when the proof is also bad.
        vm.expectRevert(TimeLockMerkleDropH21.AlreadyClaimed.selector);
        vault.claim(0, keccak256("not a leaf"), junk);

        // After expiry, DropExpired wins over both.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        vault.claim(0, keccak256("not a leaf"), junk);
        vm.expectRevert(TimeLockMerkleDropH21.DropExpired.selector);
        vault.claim(1, keccak256("not a leaf"), junk);
    }

    // ───────────────────────────────── claim: bad proofs ─────────────────────────────────

    function test_claim_invalidProofReverts() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory empty = new bytes32[](0);
        bytes32[] memory good = _proof(0);

        // A leaf with no proof.
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, leaves[0], empty);

        // The zero leaf.
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, bytes32(0), empty);

        // The proof of another leaf.
        bytes32[] memory other = _proof(4);
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, leaves[0], other);

        // A truncated proof.
        bytes32[] memory truncated = new bytes32[](good.length - 1);
        for (uint256 i; i < truncated.length; ++i) {
            truncated[i] = good[i];
        }
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, leaves[0], truncated);

        // A proof with one element too many.
        bytes32[] memory extended = new bytes32[](good.length + 1);
        for (uint256 i; i < good.length; ++i) {
            extended[i] = good[i];
        }
        extended[good.length] = keccak256("extra");
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, leaves[0], extended);

        // A leaf that is not in the tree, with a real proof.
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, _leafFor(0, stranger), good);

        // The production root means nothing to the test tree, and the reverse.
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        vault.claim(0, REAL_ROOT, empty);
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        drop.claim(0, testRoot, empty);
        vm.expectRevert(TimeLockMerkleDropH21.InvalidProof.selector);
        drop.claim(0, leaves[0], good);

        // None of the failures left a mark, and the real proof still works.
        _assertUnclaimed(vault, 0);
        _assertUnclaimed(drop, 0);
        vault.claim(0, leaves[0], good);
        assertTrue(vault.isClaimed(0));
    }

    // ───────────────────── claim: what the contract deliberately does not bind ─────────────────────

    /// @dev Documented behaviour, pinned here so a change to it is noticed: the leaf is opaque, so
    /// the same leaf can be recorded by any caller at any free index.
    function test_claim_leafIsNotBoundToIndexOrCaller() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        vm.prank(stranger);
        vault.claim(999, leaves[0], proof);
        _assertClaimed(vault, 999, stranger, leaves[0], UNLOCK_AT);

        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], proof);
        _assertClaimed(vault, 0, _claimant(0), leaves[0], UNLOCK_AT);
    }

    /// @dev Documented behaviour: OpenZeppelin's verifier accepts any node of the tree, so an inner
    /// node with the rest of its path, and the root with an empty proof, both pass.
    function test_claim_acceptsInnerNodesAndTheRootItself() public {
        vm.warp(UNLOCK_AT);

        bytes32 inner = MerkleTreeBuilder.hashPair(leaves[0], leaves[1]);
        bytes32[] memory leafProof = _proof(0);
        bytes32[] memory innerProof = new bytes32[](leafProof.length - 1);
        for (uint256 i; i < innerProof.length; ++i) {
            innerProof[i] = leafProof[i + 1];
        }
        assertTrue(vault.verifyLeaf(inner, innerProof));
        vault.claim(100, inner, innerProof);
        assertTrue(vault.isClaimed(100));

        bytes32[] memory empty = new bytes32[](0);
        assertTrue(vault.verifyLeaf(testRoot, empty));
        vault.claim(101, testRoot, empty);
        assertTrue(vault.isClaimed(101));
    }

    // ───────────────────────────────── claim: storage ─────────────────────────────────

    /// @dev Storage layout: slot 0 is ReentrancyGuard's status, slot 1 the bitmap, slot 2 the records.
    function test_claim_packsClaimedFlagsIntoBitmapWords() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        uint256[6] memory indexes = [uint256(0), 1, 255, 256, 257, type(uint256).max];
        for (uint256 i; i < indexes.length; ++i) {
            vault.claim(indexes[i], leaves[0], proof);
        }

        uint256 word0 = uint256(vm.load(address(vault), keccak256(abi.encode(uint256(0), uint256(1)))));
        uint256 word1 = uint256(vm.load(address(vault), keccak256(abi.encode(uint256(1), uint256(1)))));
        uint256 wordMax = uint256(vm.load(address(vault), keccak256(abi.encode(type(uint256).max >> 8, uint256(1)))));
        assertEq(word0, (1 << 0) | (1 << 1) | (1 << 255), "indexes 0, 1 and 255 share one word");
        assertEq(word1, (1 << 0) | (1 << 1), "indexes 256 and 257 share the next word");
        assertEq(wordMax, 1 << 255, "the last index is the top bit of the last word");

        // Neighbours of claimed indexes stay unclaimed.
        _assertUnclaimed(vault, 2);
        _assertUnclaimed(vault, 254);
        _assertUnclaimed(vault, 258);
        _assertUnclaimed(vault, type(uint256).max - 1);
    }

    function test_claim_storesClaimantAndTimeInOneSlot() public {
        vm.warp(UNLOCK_AT + 4321);
        vm.prank(_claimant(2));
        vault.claim(2, leaves[2], _proof(2));

        bytes32 base = keccak256(abi.encode(uint256(2), uint256(2)));
        uint256 packed = uint256(vm.load(address(vault), base));
        assertEq(address(uint160(packed)), _claimant(2), "claimant in the low 160 bits");
        assertEq(packed >> 160, UNLOCK_AT + 4321, "claimedAt above it");
        assertEq(vm.load(address(vault), bytes32(uint256(base) + 1)), leaves[2], "leaf in the next slot");
    }

    function test_claim_isNotPayableAndMovesNoEth() public {
        vm.deal(address(vault), 3 ether);
        vm.deal(_claimant(0), 1 ether);
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        vm.prank(_claimant(0));
        (bool ok,) = address(vault).call{value: 1 wei}(abi.encodeCall(vault.claim, (0, leaves[0], proof)));
        assertFalse(ok, "claim accepted value");

        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], proof);
        assertEq(address(vault).balance, 3 ether, "claim moved ETH out of the vault");
        assertEq(_claimant(0).balance, 1 ether, "claim paid or charged the claimant");
    }

    // ───────────────────────────────── verifyLeaf ─────────────────────────────────

    function test_verifyLeaf_isIndependentOfTimeAndClaims() public {
        bytes32[] memory proof = _proof(1);
        bytes32[] memory wrong = _proof(2);

        vm.warp(1);
        assertTrue(vault.verifyLeaf(leaves[1], proof));
        assertFalse(vault.verifyLeaf(leaves[1], wrong));

        vm.warp(UNLOCK_AT);
        vault.claim(1, leaves[1], proof);
        assertTrue(vault.verifyLeaf(leaves[1], proof));

        vm.warp(EXPIRES_AT + 1);
        assertTrue(vault.verifyLeaf(leaves[1], proof));
        assertFalse(vault.verifyLeaf(leaves[1], wrong));
        assertFalse(drop.verifyLeaf(leaves[1], proof), "test leaf verified against the production root");
    }

    // ───────────────────────────────── funding and sweep ─────────────────────────────────

    function test_receive_acceptsEthAndEmitsFunded() public {
        vm.deal(stranger, 2 ether);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH21.Funded(stranger, 2 ether);
        vm.prank(stranger);
        (bool ok,) = address(drop).call{value: 2 ether}("");
        assertTrue(ok);
        assertEq(address(drop).balance, 2 ether);
    }

    function test_sweep_revertsForOwnerUntilExpiry() public {
        vm.deal(address(drop), 1 ether);
        uint256[4] memory times = [uint256(1), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH21.NotYetExpired.selector);
            drop.sweepAfterExpiry(recipient);
        }
        assertEq(address(drop).balance, 1 ether);
        assertEq(recipient.balance, 0);
    }

    function test_sweep_succeedsForOwnerExactlyAtExpiry() public {
        vm.deal(address(drop), 1.5 ether);
        vm.warp(EXPIRES_AT);

        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH21.SweptAfterExpiry(recipient, 1.5 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);

        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 1.5 ether);
    }

    function test_sweep_revertsForEveryoneElse_beforeAndAfterExpiry() public {
        vm.deal(address(drop), 1 ether);
        address[3] memory callers = [stranger, address(this), recipient];
        uint256[3] memory times = [UNLOCK_AT, EXPIRES_AT, EXPIRES_AT + 30 days];
        for (uint256 t; t < times.length; ++t) {
            vm.warp(times[t]);
            for (uint256 c; c < callers.length; ++c) {
                vm.prank(callers[c]);
                vm.expectRevert(TimeLockMerkleDropH21.NotOwner.selector);
                drop.sweepAfterExpiry(payable(callers[c]));
            }
        }
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweep_revertsForZeroRecipient() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH21.ZeroRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        assertEq(address(drop).balance, 1 ether);
    }

    function test_sweep_withEmptyVaultSucceedsWithZeroAmount() public {
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH21.SweptAfterExpiry(recipient, 0);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 0);
    }

    function test_sweep_revertsWhenRecipientRefusesAndKeepsTheBalance() public {
        RejectingRecipient rejecting = new RejectingRecipient();
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);

        vm.prank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH21.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(drop).balance, 1 ether);

        // The owner is not stuck: another recipient works.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
    }

    function test_sweep_canBeRepeatedForEthThatArrivesLater() public {
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT + 1);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);

        vm.deal(stranger, 2 ether);
        vm.prank(stranger);
        (bool ok,) = address(drop).call{value: 2 ether}("");
        assertTrue(ok);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 3 ether);
        assertEq(address(drop).balance, 0);
    }

    /// @dev Puts a contract at the owner's address that calls sweepAfterExpiry again while it is being
    /// paid. The inner call passes the owner check, so only the reentrancy guard stops it.
    function test_sweep_reentrantCallByOwnerIsRefusedByTheGuard() public {
        vm.etch(OWNER, address(new ReenteringOwner()).code);
        ReenteringOwner reentering = ReenteringOwner(payable(OWNER));
        reentering.arm(drop);

        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        reentering.sweepToSelf();

        assertEq(reentering.payments(), 1, "owner was paid more than once");
        assertEq(
            bytes4(reentering.innerRevert()),
            ReentrancyGuard.ReentrancyGuardReentrantCall.selector,
            "inner call was not stopped by the guard"
        );
        assertEq(OWNER.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function test_sweep_doesNotTouchClaimRecords() public {
        vm.warp(UNLOCK_AT);
        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], _proof(0));

        vm.deal(address(vault), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        vault.sweepAfterExpiry(recipient);

        _assertClaimed(vault, 0, _claimant(0), leaves[0], UNLOCK_AT);
        _assertUnclaimed(vault, 1);
    }
}
