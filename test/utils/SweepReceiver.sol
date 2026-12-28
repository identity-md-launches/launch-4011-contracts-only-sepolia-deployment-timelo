// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev Make delivery observable independently of the vault's pre-transfer event.
/// Return one wei of each nonzero payment as a new deposit during the callback.
contract SweepReceiver {
    event Received(address indexed sender, uint256 amount);

    uint256 public payments;

    receive() external payable {
        ++payments;
        emit Received(msg.sender, msg.value);
        if (msg.value != 0) {
            (bool sent,) = msg.sender.call{value: 1 wei}("");
            require(sent, "refund failed");
        }
    }
}
