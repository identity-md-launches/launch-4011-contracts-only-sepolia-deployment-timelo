// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only Merkle tree builder using the pair hashing OpenZeppelin's MerkleProof verifies:
/// keccak256 of the two nodes in ascending order. A node without a sibling is carried up unchanged.
library MerkleTreeBuilder {
    /// @notice Root of the tree over `leaves` and the proof for the leaf at `position`.
    function build(bytes32[] memory leaves, uint256 position)
        internal
        pure
        returns (bytes32 root, bytes32[] memory proof)
    {
        uint256 width = leaves.length;
        require(width > 0 && position < width, "MerkleTreeBuilder: bad input");

        bytes32[] memory layer = new bytes32[](width);
        for (uint256 i; i < width; ++i) {
            layer[i] = leaves[i];
        }

        bytes32[] memory siblings = new bytes32[](256);
        uint256 depth;
        while (width > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < width) siblings[depth++] = layer[sibling];

            uint256 nextWidth = (width + 1) / 2;
            for (uint256 i; i < nextWidth; ++i) {
                uint256 left = 2 * i;
                layer[i] = left + 1 < width ? hashPair(layer[left], layer[left + 1]) : layer[left];
            }
            width = nextWidth;
            position /= 2;
        }

        root = layer[0];
        proof = new bytes32[](depth);
        for (uint256 i; i < depth; ++i) {
            proof[i] = siblings[i];
        }
    }

    /// @notice Commutative hash of two nodes, as OpenZeppelin's Hashes.commutativeKeccak256.
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }
}
