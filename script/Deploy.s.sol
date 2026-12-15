// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {Pythia} from "../src/Pythia.sol";
import {IChatModel} from "../src/interfaces/IChatModel.sol";
import {IPoidhV3} from "../src/interfaces/IPoidhV3.sol";

/// forge script script/Deploy.s.sol --rpc-url $ETH_RPC_URL --account <keystore-name> --broadcast
/// PYTHIA_LINK sets the app URL written into every claim description (fixed forever at deploy).
contract Deploy is Script {
    IChatModel constant CHAT = IChatModel(0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0);
    IPoidhV3 constant POIDH = IPoidhV3(0xE731dFadBFf20542E10D09D26Fc71445C70d4232);

    function run() external returns (Pythia p) {
        require(block.chainid == 1, "mainnet only");
        require(CHAT.supportsInterface(0x1086fc89), "not ChatEVM");
        require(POIDH.claimCounter() > 0, "not poidh");
        string memory link = vm.envOr("PYTHIA_LINK", string("https://pythia-1601.vercel.app"));
        vm.startBroadcast();
        p = new Pythia(CHAT, POIDH, link);
        vm.stopBroadcast();
        console2.log("Pythia:", address(p));
    }
}
