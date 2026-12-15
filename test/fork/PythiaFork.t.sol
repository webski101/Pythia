// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {Pythia} from "../../src/Pythia.sol";
import {IChatModel} from "../../src/interfaces/IChatModel.sol";
import {IPoidhV3} from "../../src/interfaces/IPoidhV3.sol";

interface INFT {
    function tokenURI(uint256) external view returns (string memory);
    function ownerOf(uint256) external view returns (address);
}

/// @notice Runs against real mainnet state: the real ChatEVM (0x3165...) and the real PoidhV3 (0xE731...).
///         ETH_RPC_URL must point at a mainnet RPC that allows 16,777,216-gas calls. Skipped when unset.
contract PythiaForkTest is Test {
    IChatModel constant CHAT = IChatModel(0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0);
    IPoidhV3 constant POIDH = IPoidhV3(0xE731dFadBFf20542E10D09D26Fc71445C70d4232);
    address constant NFT = 0x9c5F45D5e1382e4058D334d93C6c01442012a4D9;

    Pythia pythia;
    address asker = makeAddr("asker");
    address waker = makeAddr("waker");
    address waker2 = makeAddr("waker2");

    function setUp() public {
        string memory rpc = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc);
        pythia = new Pythia(CHAT, POIDH, "https://pythia-1601.vercel.app");
        vm.deal(address(pythia), 0); // the default test-deploy address holds real mainnet dust; start empty
        vm.deal(asker, 1 ether);
    }

    function _post(string memory name, uint256 value) internal returns (uint256 id) {
        vm.prank(asker, asker); // EOA: poidh requires msg.sender == tx.origin to create bounties
        POIDH.createSoloBounty{value: value}(name, "posted by the pythia fork test");
        id = POIDH.bountyCounter() - 1;
    }

    function _wake(address who, uint256 id) internal returns (uint256 claimId, uint256 used) {
        vm.roll(block.number + 1);
        vm.prank(who, who);
        uint256 g = gasleft();
        claimId = pythia.answer(id);
        used = g - gasleft();
    }

    function test_fork_fullLoop() public {
        // 1. an EOA posts an ask-bounty
        vm.fee(0.1 gwei);
        uint256 id = _post("ask chatevm: what should i build next", 0.002 ether);

        // 2. anyone wakes Pythia: a real claim appears, filed by Pythia, with the card as its tokenURI
        uint256 before = waker.balance;
        (uint256 claimId, uint256 used) = _wake(waker, id);
        _checkClaim(id, claimId);
        (address w, uint256 owed) = pythia.owedOf(claimId);
        assertEq(w, waker);
        assertLe(owed, (used + 21_600) * block.basefee, "owed <= gas really burnt at basefee");
        console2.log("answer() gas:", used);
        console2.log("gas owed to waker (wei):", owed);

        // 3. the issuer accepts the reading; sweep() pulls the payout into the treasury
        vm.prank(asker, asker);
        POIDH.acceptClaim(id, claimId);
        assertEq(INFT(NFT).ownerOf(claimId), asker); // the card NFT goes to the asker
        uint256 g = gasleft();
        uint256 swept = pythia.sweep();
        console2.log("sweep() gas:", g - gasleft());
        assertEq(swept, 0.002 ether * 9750 / 10000, "payout minus 2.5% fee");
        assertEq(pythia.treasury(), swept);

        // 4. the accepted reading pays its waker back (anyone can trigger it)
        vm.prank(waker2);
        g = gasleft();
        uint256 paid = pythia.payBack(claimId);
        console2.log("payBack() gas:", g - gasleft());
        assertEq(paid, owed);
        assertEq(waker.balance - before, owed, "waker refunded");
        assertEq(pythia.treasury(), swept - owed, "the surplus stays in the treasury");
        (, uint96 refundedTotal, uint96 earned) = pythia.totals();
        assertEq(refundedTotal, owed);
        assertEq(earned, swept);

    }

    function test_fork_cancelledNeverPaysBack() public {
        uint256 id2 = _post("ask chatevm: is the sea awake", 0.002 ether);
        (uint256 c2,) = _wake(waker2, id2);
        vm.prank(asker, asker);
        POIDH.cancelSoloBounty(id2);
        vm.expectRevert(Pythia.NotAccepted.selector);
        pythia.payBack(c2);
    }

    function _checkClaim(uint256 id, uint256 claimId) internal {
        (, address issuer, uint256 bId,, string memory reply, string memory desc,, bool accepted) = POIDH.claims(claimId);
        assertEq(issuer, address(pythia), "claim issuer");
        assertEq(bId, id);
        assertFalse(accepted);
        assertGt(bytes(reply).length, 0);
        string memory uri = INFT(NFT).tokenURI(claimId);
        assertEq(_prefix(bytes(uri), 26), "data:image/svg+xml;base64,");
        assertEq(INFT(NFT).ownerOf(claimId), address(POIDH)); // escrowed by poidh until accepted
        console2.log("reply:", reply);
        console2.log("description:", desc);
        console2.log("uri bytes:", bytes(uri).length);
        vm.writeFile("gas/fork-card-uri.txt", uri);
        // the reading is replayable by anyone: same prompt, same seed, same reply
        (,,,, bytes memory askedPrompt, bytes32 seed) = _lastReading();
        IChatModel.Answer memory again = CHAT.replay(askedPrompt, seed);
        assertEq(again.reply, bytes(reply), "replay must reproduce the reply");
    }

    /// @dev The gas table for P0: replay alone vs a full wake, over a spread of prompts and seeds.
    function test_fork_gasTable() public {
        string[6] memory qs = [
            "hello",
            "what should i build next",
            "is the sea awake",
            "tell me something true about winter and old friends",
            "why do we keep the lights on when nobody is home",
            "should i quit my job and sail around the world alone"
        ];
        uint256 maxReplay;
        uint256 maxOver;
        for (uint256 i; i < qs.length; i++) {
            uint256 id = _post(string.concat("ask chatevm: ", qs[i]), 0.001 ether);
            (uint256 claimId, uint256 used) = _wake(waker, id);
            (,,,, bytes memory asked, bytes32 seed) = _lastReading();
            uint256 g = gasleft();
            CHAT.replay(asked, seed);
            uint256 r = g - gasleft();
            (,,,, string memory reply,,,) = POIDH.claims(claimId);
            console2.log(string.concat("[", qs[i], "] -> ", reply));
            console2.log("   replay gas / answer gas / overhead:", r, used, used - r);
            if (r > maxReplay) maxReplay = r;
            if (used - r > maxOver) maxOver = used - r;
        }
        console2.log("max replay seen:", maxReplay);
        console2.log("max non-model overhead seen:", maxOver);
        console2.log("worst case = card max 14.6M + overhead:", 14_600_000 + maxOver);
    }

    /// @dev What a "too long" costs before Pythia retries with fewer words.
    function test_fork_tooLongCost() public view {
        bytes memory p = "antidisestablishmentarian floccinaucinihilipilification sesquipedalian";
        uint256 g = gasleft();
        try CHAT.replay(p, bytes32(uint256(1))) {
            console2.log("unexpectedly fit");
        } catch Error(string memory reason) {
            console2.log("revert reason:", reason);
        }
        console2.log("too long cost (oracle):", g - gasleft());
        bytes memory q = "one two three four five six seven eight nine ten eleven twelve";
        g = gasleft();
        try CHAT.replay(q, bytes32(uint256(1))) {
            console2.log("12 words fit");
        } catch Error(string memory reason) {
            console2.log("12 words:", reason);
        }
        console2.log("12-word call cost:", g - gasleft());
    }

    function test_fork_retriesThenAnswers() public {
        // 12 short words that tokenize to far more than 12 tokens -> "too long" -> Pythia retries with fewer words
        uint256 id = _post("ask chatevm: xq zv kj pw rt mn bl qz wx yv jk lp", 0.001 ether);
        (uint256 claimId, uint256 used) = _wake(waker, id);
        (,,,, bytes memory asked,) = _lastReading();
        console2.log("asked after retries:", string(asked));
        console2.log("answer() gas with retries:", used);
        assertLt(bytes(asked).length, 35, "a shorter prompt was asked");
        (, address issuer,,,,,,) = POIDH.claims(claimId);
        assertEq(issuer, address(pythia));
    }

    // ------------------------------------------------------------------ helpers


    function _lastReading()
        internal
        view
        returns (uint256 bountyId, uint256 claimId, address w, bytes memory reply, bytes memory prompt, bytes32 seed)
    {
        // replay the event from storage of the claim description instead of logs: parse "seed: 0x..." and "asked: ..."
        uint256 cid = POIDH.claimCounter() - 1;
        (,, uint256 bid,, string memory r, string memory d,,) = POIDH.claims(cid);
        (prompt, seed) = _parseDesc(bytes(d));
        return (bid, cid, address(0), bytes(r), prompt, seed);
    }

    function _parseDesc(bytes memory d) internal pure returns (bytes memory asked, bytes32 seed) {
        // "pythia v1 | asked: <p> | read: <r> | seed: 0x<64> | ..."
        uint256 s = 19; // len("pythia v1 | asked: ")
        uint256 e = _find(d, " | read: ", s);
        asked = new bytes(e - s);
        for (uint256 i; i < asked.length; i++) asked[i] = d[s + i];
        uint256 k = _find(d, " | seed: 0x", e) + 11;
        bytes memory hex64 = new bytes(64);
        for (uint256 i; i < 64; i++) hex64[i] = d[k + i];
        seed = vm.parseBytes32(string.concat("0x", string(hex64)));
    }

    function _find(bytes memory h, bytes memory n, uint256 from) internal pure returns (uint256) {
        for (uint256 i = from; i + n.length <= h.length; i++) {
            bool m = true;
            for (uint256 j; j < n.length; j++) if (h[i + j] != n[j]) { m = false; break; }
            if (m) return i;
        }
        revert("not found");
    }

    function _prefix(bytes memory b, uint256 n) internal pure returns (string memory) {
        bytes memory o = new bytes(n);
        for (uint256 i; i < n; i++) o[i] = b[i];
        return string(o);
    }
}
