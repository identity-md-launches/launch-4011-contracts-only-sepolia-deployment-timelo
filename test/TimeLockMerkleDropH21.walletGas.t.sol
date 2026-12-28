// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {SweepReceiver} from "./utils/SweepReceiver.sol";
import {WalletGas} from "./utils/WalletGas.sol";

contract TimeLockMerkleDropH21WalletGasTest is DropFixture, WalletGas {
    function test_walletGas_funding() public {
        address funder = _claimant(0);
        vm.deal(funder, 1 ether);
        assertSameAtWalletGas(funder, address(drop), 1 ether, "");
    }

    function test_walletGas_firstClaimAndSecondBitInSameWord() public {
        vm.warp(UNLOCK_AT);
        bytes memory first = abi.encodeCall(vault.claim, (0, leaves[0], _proof(0)));
        assertSameAtWalletGas(_claimant(0), address(vault), first);

        vm.prank(_claimant(0));
        vault.claim(0, leaves[0], _proof(0));
        vm.warp(EXPIRES_AT - 1);
        bytes memory second = abi.encodeCall(vault.claim, (1, leaves[1], _proof(1)));
        assertSameAtWalletGas(_claimant(1), address(vault), second);
    }

    function test_walletGas_sweepToEOA() public {
        vm.deal(address(drop), 1 wei);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(_claimant(1)))));
    }

    function test_walletGas_sweepMustCompleteRecipientCallback() public {
        SweepReceiver receiver = new SweepReceiver();
        vm.deal(address(drop), 1 ether);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(address(receiver)))));

        // The gas comparison restores the snapshot. Check the actual transfer and nested funding too.
        vm.expectEmit(address(receiver));
        emit SweepReceiver.Received(address(drop), 1 ether);
        vm.expectEmit(address(drop));
        emit TimeLockMerkleDropH21.Funded(address(receiver), 1 wei);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(receiver)));
        assertEq(receiver.payments(), 1);
        assertEq(address(receiver).balance, 1 ether - 1 wei);
        assertEq(address(drop).balance, 1 wei);
    }
}
