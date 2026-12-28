// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployTimeLockMerkleDropH21} from "../script/DeployTimeLockMerkleDropH21.s.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";

contract DeployTimeLockMerkleDropH21Test is Test {
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    function test_deploy_producesTheContractWithItsConstants() public {
        DeployTimeLockMerkleDropH21 script = new DeployTimeLockMerkleDropH21();
        TimeLockMerkleDropH21 drop = script.deploy();

        assertEq(address(drop).code, type(TimeLockMerkleDropH21).runtimeCode, "unexpected runtime code");
        assertEq(address(drop).balance, 0);
        assertEq(drop.symbol(), "TLMD21");
        assertEq(drop.DROP_HOUR(), 21);
        assertEq(drop.UNLOCK_AT(), 1_798_725_600);
        assertEq(drop.EXPIRES_AT(), 1_798_812_000);
        assertEq(drop.MERKLE_ROOT(), 0xc1cdb32978d33508c15b2352167019219ef1c07ddf88d7553c666f1390daa47f);
    }

    /// @dev Whoever deploys, the owner is the launch's owner: never the deployer, the script or tx.origin.
    function testFuzz_deploy_ownerDoesNotDependOnTheDeployer(address deployer, address origin) public {
        vm.assume(deployer != OWNER && origin != OWNER);
        DeployTimeLockMerkleDropH21 script = new DeployTimeLockMerkleDropH21();

        vm.prank(deployer, origin);
        TimeLockMerkleDropH21 drop = script.deploy();

        assertEq(drop.owner(), OWNER);
        assertTrue(drop.owner() != deployer && drop.owner() != origin && drop.owner() != address(script));

        vm.warp(drop.EXPIRES_AT());
        vm.prank(deployer, origin);
        vm.expectRevert(TimeLockMerkleDropH21.NotOwner.selector);
        drop.sweepAfterExpiry(payable(deployer));
    }

    function test_initCode_takesNoConstructorArguments() public {
        bytes memory initCode = type(TimeLockMerkleDropH21).creationCode;
        address created;
        assembly ("memory-safe") {
            created := create2(0, add(initCode, 0x20), mload(initCode), 0x21)
        }
        assertTrue(created != address(0), "bare init code did not deploy");
        assertEq(created.code, type(TimeLockMerkleDropH21).runtimeCode);
        assertEq(TimeLockMerkleDropH21(payable(created)).owner(), OWNER);
    }
}
