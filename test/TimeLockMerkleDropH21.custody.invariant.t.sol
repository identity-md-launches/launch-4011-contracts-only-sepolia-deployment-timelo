// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {SweepReceiver} from "./utils/SweepReceiver.sol";

/// @dev Model the unmodified drop through the last second of claims and repeated sweeps.
contract CustodyHandler is Test {
    TimeLockMerkleDropH21 private immutable drop;
    address private immutable owner;
    uint256 private immutable expiry;
    address payable private immutable wallet;
    address payable private immutable receiver;

    uint256 public funded;
    uint256 public paidToWallet;
    uint256 public keptByReceiver;
    uint256 public callbacks;
    bool public unexpectedOutcome;

    constructor(TimeLockMerkleDropH21 drop_, address payable wallet_, SweepReceiver receiver_) {
        drop = drop_;
        owner = drop_.owner();
        expiry = drop_.EXPIRES_AT();
        wallet = wallet_;
        receiver = payable(address(receiver_));
    }

    function advance(uint32 elapsed) external {
        vm.warp(block.timestamp < expiry ? expiry : block.timestamp + elapsed);
    }

    function fund(uint96 amount, bool directCredit) external {
        if (directCredit) {
            // Model ETH arriving without executing receive().
            vm.deal(address(drop), address(drop).balance + amount);
        } else {
            vm.deal(address(this), amount);
            (bool ok,) = address(drop).call{value: amount}("");
            if (!ok) unexpectedOutcome = true;
        }
        funded += amount;
    }

    function sweep(bool asOwner, uint8 choice) external {
        // This handler has no payable fallback, so it also serves as a refusing recipient.
        address payable[4] memory recipients = [wallet, receiver, payable(address(this)), payable(address(0))];
        address payable to = recipients[bound(choice, 0, recipients.length - 1)];
        bytes4 expected;
        if (!asOwner) expected = TimeLockMerkleDropH21.NotOwner.selector;
        else if (block.timestamp < expiry) expected = TimeLockMerkleDropH21.NotYetExpired.selector;
        else if (to == address(0)) expected = TimeLockMerkleDropH21.ZeroRecipient.selector;
        else if (to == address(this)) expected = TimeLockMerkleDropH21.SweepFailed.selector;

        // An intermediary must have no authority even when the owner originates the transaction.
        vm.prank(asOwner ? owner : address(this), owner);
        (bool ok, bytes memory result) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (to)));

        // Handler reverts can be discarded by the invariant runner. Keep mismatches in state.
        if (expected != bytes4(0)) {
            if (ok || result.length != 4 || bytes4(result) != expected) unexpectedOutcome = true;
            return;
        }
        if (!ok) unexpectedOutcome = true;

        // Advance the model from inputs alone, independently of the observed balances.
        uint256 amount = funded - paidToWallet - keptByReceiver;
        if (to == wallet) {
            paidToWallet += amount;
        } else {
            ++callbacks;
            if (amount != 0) keptByReceiver += amount - 1 wei;
        }
    }
}

contract TimeLockMerkleDropH21CustodyInvariantTest is DropFixture {
    CustodyHandler private handler;
    SweepReceiver private receiver;
    address payable private wallet;

    function setUp() public override {
        vm.warp(EXPIRES_AT - 1);
        drop = new TimeLockMerkleDropH21();
        wallet = payable(_claimant(0));
        receiver = new SweepReceiver();
        handler = new CustodyHandler(drop, wallet, receiver);
        targetContract(address(handler));

        handler.fund(1 wei, false);
        vm.prank(wallet);
        drop.claim(type(uint256).max, REAL_ROOT, new bytes32[](0));
    }

    function invariant_onlyEligibleSweepsSucceedAndEveryWeiIsAccountedFor() public view {
        assertFalse(handler.unexpectedOutcome(), "unexpected funding or sweep result");
        assertEq(wallet.balance, handler.paidToWallet(), "wallet proceeds");
        assertEq(address(receiver).balance, handler.keptByReceiver(), "receiver proceeds net of refunds");
        assertEq(receiver.payments(), handler.callbacks(), "callback count");
        assertEq(address(drop).balance + wallet.balance + address(receiver).balance, handler.funded(), "ETH lost");
    }

    function invariant_sweepsPreserveTheFinalClaim() public view {
        assertEq(drop.isWindowOpen(), block.timestamp == EXPIRES_AT - 1);
        _assertClaimed(drop, type(uint256).max, wallet, REAL_ROOT, EXPIRES_AT - 1);
        _assertUnclaimed(drop, type(uint256).max - 1);
        assertEq(drop.totalSupply(), 0);
    }

    /// @dev Even a sequence ending in a refused transfer or a callback refund must be recoverable.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(wallet);
        assertEq(address(drop).balance, 0);
        assertEq(wallet.balance, handler.funded() - handler.keptByReceiver());
    }
}
