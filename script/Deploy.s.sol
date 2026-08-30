// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { CooperativeTreasury } from "../src/CooperativeTreasury.sol";
import { Script } from "forge-std/Script.sol";

contract DeployCooperativeTreasury is Script {
    function run() external returns (CooperativeTreasury treasury) {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");

        address deployer = vm.addr(deployerPrivateKey);

        vm.startBroadcast(deployerPrivateKey);

        treasury = new CooperativeTreasury(deployer);

        vm.stopBroadcast();
    }
}
