// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH21} from "../../src/TimeLockMerkleDropH21.sol";
import {MerkleTreeBuilder} from "./MerkleTreeBuilder.sol";

/// @notice Shared setup. Two instances are used:
///
/// - `drop` is the contract exactly as it is deployed, with the production `MERKLE_ROOT`. Nobody but
///   the requester knows leaves of that tree, so the only proofs these tests can present to it are
///   invalid ones, plus the root itself with an empty proof (which OpenZeppelin's verifier accepts).
/// - `vault` is the same deployed runtime bytecode with the 32 bytes of the production root replaced
///   by the root of a tree built here (`_deployWithRoot`). Nothing else differs, so real multi-leaf
///   proofs can be exercised against the code that ships rather than against a copy of it.
///
/// The expected values below are written out as literals, independently of the contract's constants.
abstract contract DropFixture is Test {
    uint256 internal constant UNLOCK_AT = 1_798_725_600; // 2026-12-31T14:00:00Z
    uint256 internal constant EXPIRES_AT = 1_798_812_000; // 2027-01-01T14:00:00Z
    bytes32 internal constant REAL_ROOT = 0xc1cdb32978d33508c15b2352167019219ef1c07ddf88d7553c666f1390daa47f;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint8 internal constant DROP_HOUR = 21;

    /// @dev Odd on purpose, so one branch of the test tree has a node carried up without a sibling.
    uint256 internal constant TREE_SIZE = 5;

    TimeLockMerkleDropH21 internal drop;
    TimeLockMerkleDropH21 internal vault;
    bytes32[] internal leaves;
    bytes32 internal testRoot;

    function setUp() public virtual {
        drop = new TimeLockMerkleDropH21();
        for (uint256 i; i < TREE_SIZE; ++i) {
            leaves.push(_leafFor(i, _claimant(i)));
        }
        (testRoot,) = MerkleTreeBuilder.build(leaves, 0);
        vault = _deployWithRoot(testRoot);
    }

    /// @dev Deploys the contract and swaps the production root in its runtime code for `newRoot`.
    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH21 patched) {
        patched = new TimeLockMerkleDropH21();
        bytes memory code = address(patched).code;
        uint256 length = code.length;
        uint256 hits;
        for (uint256 i; i + 32 <= length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 0x20), i))
            }
            if (word == REAL_ROOT) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 0x20), i), newRoot)
                }
                ++hits;
                i += 31;
            }
        }
        require(hits > 0, "fixture: production root not found in runtime code");
        vm.etch(address(patched), code);
        require(patched.MERKLE_ROOT() == newRoot, "fixture: root not replaced");
        require(address(patched).code.length == address(drop).code.length, "fixture: code length changed");
    }

    /// @dev Leaf format of the test tree only; the contract treats leaves as opaque.
    function _leafFor(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
    }

    function _claimant(uint256 index) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("tlmd21.claimant", index)))));
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory proof) {
        (, proof) = MerkleTreeBuilder.build(leaves, position);
    }

    /// @dev A tree of `count` distinct leaves derived from `seed`.
    function _randomLeaves(uint256 seed, uint256 count) internal pure returns (bytes32[] memory out) {
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = keccak256(abi.encode(seed, i));
        }
    }

    function _assertUnclaimed(TimeLockMerkleDropH21 target, uint256 index) internal view {
        assertFalse(target.isClaimed(index), "index claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, address(0), "claimant set");
        assertEq(leaf, bytes32(0), "leaf set");
        assertEq(claimedAt, 0, "claimedAt set");
    }

    function _assertClaimed(
        TimeLockMerkleDropH21 target,
        uint256 index,
        address expectedClaimant,
        bytes32 expectedLeaf,
        uint256 expectedTime
    ) internal view {
        assertTrue(target.isClaimed(index), "index not claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = target.claimRecord(index);
        assertEq(claimant, expectedClaimant, "claimant");
        assertEq(leaf, expectedLeaf, "leaf");
        assertEq(uint256(claimedAt), expectedTime, "claimedAt");
    }
}
