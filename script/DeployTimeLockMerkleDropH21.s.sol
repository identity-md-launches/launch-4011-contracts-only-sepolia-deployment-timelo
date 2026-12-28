// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH21} from "../src/TimeLockMerkleDropH21.sol";

/// @notice Rehearsal script. The production launch is made by the IdentityMD factory from the built
/// bytecode; this script exists so the same deployment can be reviewed and simulated by anyone.
/// It takes no configuration: every parameter of the drop is a constant of the contract.
contract DeployTimeLockMerkleDropH21 is Script {
    /// @notice Simulates, or with `--broadcast` sends, the deployment from the account forge is given.
    function run() external returns (TimeLockMerkleDropH21 drop) {
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }

    /// @notice Deploys the drop. No argument, no value, and no dependence on the deployer.
    function deploy() public returns (TimeLockMerkleDropH21 drop) {
        drop = new TimeLockMerkleDropH21();
    }
}
