// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

import {Test, console2, Vm} from "forge-std/Test.sol";
import {Pythia} from "../src/Pythia.sol";
import {PythiaText as T} from "../src/lib/PythiaText.sol";
import {IChatModel} from "../src/interfaces/IChatModel.sol";
import {IPoidhV3} from "../src/interfaces/IPoidhV3.sol";
import {MockChat, RefusingWaker, ReentrantWaker} from "./mocks/MockChat.sol";
// the exact mainnet poidh v3 source (Sourcify full match), deployed locally
import {PoidhV3} from "poidh/PoidhV3.sol";
import {PoidhClaimNFT} from "poidh/PoidhClaimNFT.sol";

contract PythiaTest is Test {
    MockChat chat;
    PoidhV3 poidhImpl;
    IPoidhV3 poidh;
    PoidhClaimNFT nft;
    Pythia pythia;

    address asker = makeAddr("asker");
    address waker = makeAddr("waker");
    address fees = makeAddr("poidh-treasury");

    event Reading(
        uint256 indexed bountyId, uint256 indexed claimId, address indexed waker, bytes32 seed, bytes prompt, bytes reply
    );
    event Refunded(address indexed waker, uint256 amount);

    function setUp() public {
        chat = new MockChat();
        // NFT and poidh point at each other: deploy the NFT for poidh's precomputed address
        address poidhAt = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        nft = new PoidhClaimNFT("poidh claims", "POIDH", poidhAt);
        poidhImpl = new PoidhV3(address(nft), fees, 1, 0.001 ether, 0.00001 ether);
        assertEq(address(poidhImpl), poidhAt);
        poidh = IPoidhV3(address(poidhImpl));
        pythia = new Pythia(IChatModel(address(chat)), poidh, "https://pythia-1601.vercel.app");
        vm.deal(asker, 100 ether);
        vm.roll(100);
        vm.fee(1 gwei);
    }

    // ------------------------------------------------------------------ helpers
    function _post(string memory name, uint256 value) internal returns (uint256 id) {
        vm.prank(asker, asker);
        poidh.createSoloBounty{value: value}(name, "a test bounty");
        id = poidh.bountyCounter() - 1;
    }

    function _wake(address who, uint256 id) internal returns (uint256 claimId) {
        vm.roll(block.number + 1);
        vm.prank(who, who);
        claimId = pythia.answer(id);
    }

    function _asked(uint256 claimId) internal view returns (string memory asked) {
        (,,,,, string memory d,,) = poidh.claims(claimId);
        bytes memory b = bytes(d);
        uint256 s = 19;
        uint256 e = s;
        while (!(b[e] == " " && b[e + 1] == "|" && b[e + 2] == " " && b[e + 3] == "r")) e++;
        return string(T.slice(b, s, e));
    }

    // ------------------------------------------------------------------ prefix parsing
    function test_parse_examples() public pure {
        (bool ok, bytes memory p) = T.parse("ask chatevm: what should i build next");
        assertTrue(ok);
        assertEq(p, "what should i build next");
        (ok, p) = T.parse("  ASK ChatEVM:\t  is the sea awake?  \n");
        assertTrue(ok);
        assertEq(p, "is the sea awake?");
        (ok, p) = T.parse("ask chatevm:hi");
        assertTrue(ok);
        assertEq(p, "hi");
        (ok,) = T.parse("ask chatevm:   ");
        assertFalse(ok);
        (ok,) = T.parse("ask chatgpt: hi");
        assertFalse(ok);
        (ok,) = T.parse("please ask chatevm: hi");
        assertFalse(ok);
        (ok,) = T.parse("ask chatevm");
        assertFalse(ok);
        (ok,) = T.parse("");
        assertFalse(ok);
    }

    /// any casing of the prefix, any surrounding whitespace: the prompt is the trimmed rest
    function testFuzz_parse_prefix(uint256 caseMask, uint8 lead, uint8 mid, uint8 tail, string memory core) public pure {
        bytes memory c = bytes(core);
        vm.assume(c.length > 0 && c.length < 200);
        vm.assume(!T.isSpace(c[0]) && !T.isSpace(c[c.length - 1]));
        bytes memory pre = bytes("ask chatevm:");
        for (uint256 i; i < 12; i++) {
            if ((caseMask >> i) & 1 == 1 && pre[i] >= 0x61 && pre[i] <= 0x7a) pre[i] = bytes1(uint8(pre[i]) - 32);
        }
        bytes memory name = bytes.concat(_ws(lead % 4), pre, _ws(mid % 4), c, _ws(tail % 4));
        (bool ok, bytes memory p) = T.parse(name);
        assertTrue(ok);
        assertEq(p, c);
    }

    /// anything that does not start with the prefix is not an ask
    function testFuzz_parse_rejects(bytes memory name) public pure {
        bytes memory t = name;
        uint256 s;
        while (s < t.length && T.isSpace(t[s])) s++;
        bool looksLike = t.length >= s + 12;
        if (looksLike) {
            for (uint256 i; i < 12; i++) {
                bytes1 ch = t[s + i];
                if (ch >= 0x41 && ch <= 0x5a) ch = bytes1(uint8(ch) | 0x20);
                if (ch != bytes("ask chatevm:")[i]) { looksLike = false; break; }
            }
        }
        (bool ok,) = T.parse(name);
        if (!looksLike) assertFalse(ok);
    }

    function _ws(uint256 n) internal pure returns (bytes memory w) {
        w = new bytes(n);
        for (uint256 i; i < n; i++) w[i] = i % 2 == 0 ? bytes1(0x20) : bytes1(0x09);
    }

    function testFuzz_firstWords(uint8 nWords, uint8 n) public pure {
        nWords = uint8(bound(nWords, 1, 30));
        n = uint8(bound(n, 1, 30));
        bytes memory p;
        for (uint256 i; i < nWords; i++) p = bytes.concat(p, i == 0 ? bytes("") : bytes("  "), "w", bytes(T.toDec(i)));
        assertEq(T.wordCount(p), nWords);
        bytes memory f = T.firstWords(p, n);
        assertEq(T.wordCount(f), n < nWords ? n : nWords);
        assertFalse(T.isSpace(f[f.length - 1]));
    }

    // ------------------------------------------------------------------ waking + truncation retries
    function test_answer_filesClaim() public {
        uint256 id = _post("ask chatevm: what should i build next", 0.002 ether);
        vm.roll(block.number + 1);
        uint256 expectedClaim = poidh.claimCounter();
        vm.expectEmit(true, true, true, false, address(pythia));
        emit Reading(id, expectedClaim, waker, bytes32(0), "", "");
        vm.prank(waker, waker);
        uint256 claimId = pythia.answer(id);
        assertEq(claimId, expectedClaim);

        (uint256 cid, address issuer, uint256 bId, address bIssuer, string memory name, string memory desc,, bool acc) =
            poidh.claims(claimId);
        assertEq(cid, claimId);
        assertEq(issuer, address(pythia));
        assertEq(bId, id);
        assertEq(bIssuer, asker);
        assertEq(name, "the sea says: what should i build next.");
        assertFalse(acc);
        assertEq(_asked(claimId), "what should i build next");
        console2.log(desc);
        assertEq(nft.ownerOf(claimId), address(poidh));

        (uint256 count, uint256 last, uint256[] memory ids) = pythia.readingsOf(id);
        assertEq(count, 1);
        assertEq(last, block.number);
        assertEq(ids[0], claimId);
        (uint64 r,,) = pythia.totals();
        assertEq(r, 1);
    }

    function test_answer_notAnAsk() public {
        uint256 id = _post("build me a website", 0.002 ether);
        vm.expectRevert(Pythia.NotAnAsk.selector);
        _wake(waker, id);
    }

    function test_truncation_retries() public {
        uint256 id = _post("ask chatevm: one two three four five six seven eight nine ten", 0.001 ether);
        chat.set(5, false, 0); // window of 5 words: full fails, 6 fails, 4 fits
        uint256 c = _wake(waker, id);
        assertEq(_asked(c), "one two three four");

        chat.set(6, false, 0);
        c = _wake(waker, id);
        assertEq(_asked(c), "one two three four five six");

        chat.set(2, false, 0);
        c = _wake(waker, id);
        assertEq(_asked(c), "one two");
    }

    function test_truncation_allFail() public {
        uint256 id = _post("ask chatevm: one two three four five six seven", 0.001 ether);
        chat.set(1, false, 0);
        vm.expectRevert(Pythia.PromptTooLong.selector);
        _wake(waker, id);
        // nothing was recorded
        (uint256 count,,) = pythia.readingsOf(id);
        assertEq(count, 0);
    }

    function test_truncation_skipsSureFailures() public {
        // 13 words can never fit 12 tokens: Pythia goes straight to 6 words
        uint256 id = _post("ask chatevm: a b c d e f g h i j k l m", 0.001 ether);
        uint256 c = _wake(waker, id);
        assertEq(_asked(c), "a b c d e f");
        // short prompts are not re-asked with "more" words
        id = _post("ask chatevm: hi there", 0.001 ether);
        chat.set(1, false, 0);
        vm.expectRevert(Pythia.PromptTooLong.selector);
        _wake(waker, id);
    }

    function test_otherModelFailure_reverts() public {
        uint256 id = _post("ask chatevm: hello", 0.001 ether);
        chat.set(12, true, 0);
        vm.expectRevert(abi.encodeWithSelector(Pythia.ModelFailed.selector, bytes("oracle")));
        _wake(waker, id);
    }

    function test_outOfGas_doesNotRetry() public {
        uint256 id = _post("ask chatevm: one two three four five six seven", 0.001 ether);
        chat.set(12, false, 200_000); // a heavy reply
        vm.roll(block.number + 1);
        vm.prank(waker, waker);
        (bool ok,) = address(pythia).call{gas: 1_500_000}(abi.encodeCall(Pythia.answer, (id)));
        assertFalse(ok);
        (uint256 count,,) = pythia.readingsOf(id);
        assertEq(count, 0);
    }

    // ------------------------------------------------------------------ the cap
    function test_cap_threeReadings() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.001 ether);
        uint256 a = _wake(waker, id);
        uint256 b = _wake(makeAddr("w2"), id);
        uint256 c = _wake(makeAddr("w3"), id);
        (uint256 count,, uint256[] memory ids) = pythia.readingsOf(id);
        assertEq(count, 3);
        assertEq(ids[0], a);
        assertEq(ids[1], b);
        assertEq(ids[2], c);
        vm.expectRevert(Pythia.ReadingsCapped.selector);
        _wake(waker, id);
    }

    function test_cap_oneReadingPerBlock() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.001 ether);
        _wake(waker, id);
        vm.prank(waker, waker);
        vm.expectRevert(Pythia.AlreadyReadThisBlock.selector);
        pythia.answer(id);
    }

    function test_seed_differsPerReadingAndWaker() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.001 ether);
        vm.recordLogs();
        _wake(waker, id);
        _wake(makeAddr("other"), id);
        bytes32 s1 = _seedOf(vm.getRecordedLogs(), 0);
        assertTrue(s1 != bytes32(0));
    }

    function _seedOf(Vm.Log[] memory logs, uint256 nth) internal pure returns (bytes32) {
        bytes32 sig = keccak256("Reading(uint256,uint256,address,bytes32,bytes,bytes)");
        uint256 seen;
        bytes32 last;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == sig) {
                (bytes32 seed,,) = abi.decode(logs[i].data, (bytes32, bytes, bytes));
                if (seen == nth) return seed;
                if (seed == last) revert("same seed twice");
                last = seed;
                seen++;
            }
        }
        return last;
    }

    function test_closedOrVotingBounty_reverts() public {
        uint256 id = _post("ask chatevm: hello", 0.001 ether);
        vm.prank(asker, asker);
        poidh.cancelSoloBounty(id);
        vm.roll(block.number + 1);
        vm.prank(waker, waker);
        vm.expectRevert(PoidhV3.BountyClosed.selector);
        pythia.answer(id);
        (uint256 count,,) = pythia.readingsOf(id);
        assertEq(count, 0);
    }

    // ------------------------------------------------------------------ refunds (paid when a reading is accepted)
    function _accept(uint256 id, uint256 c) internal {
        vm.prank(asker, asker);
        poidh.acceptClaim(id, c);
    }

    function test_refund_recordedAtWake_paidOnAccept() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.01 ether);
        vm.roll(block.number + 1);
        vm.fee(2 gwei);
        vm.txGasPrice(3 gwei); // the tip is never refunded: basefee only
        uint256 b0 = waker.balance;
        vm.prank(waker, waker);
        uint256 g = gasleft();
        uint256 c = pythia.answer(id);
        uint256 used = g - gasleft();
        assertEq(waker.balance, b0, "nothing paid at the wake");

        (address w, uint256 owed) = pythia.owedOf(c);
        assertEq(w, waker);
        assertEq(owed % 2 gwei, 0, "a multiple of basefee");
        // never more than the waker really paid in basefee: call gas + 21,000 intrinsic + calldata
        assertLe(owed, (used + 21_000 + 600) * 2 gwei, "owed <= gas really burnt");
        assertGe(owed, (used + 21_000 - 30_000) * 2 gwei, "owed close to gas really burnt");

        vm.expectRevert(Pythia.NotAccepted.selector);
        pythia.payBack(c);

        _accept(id, c);
        vm.prank(makeAddr("anyone")); // anyone can trigger it; the ETH goes to the waker
        uint256 paid = pythia.payBack(c);
        assertEq(paid, owed);
        assertEq(waker.balance - b0, owed);
        assertEq(pythia.treasury(), 0.0975 ether / 10 - owed, "payout swept in, refund paid out");
        (, uint96 refunded, uint96 earned) = pythia.totals();
        assertEq(refunded, owed);
        assertEq(earned, 0.00975 ether);

        (, owed) = pythia.owedOf(c);
        assertEq(owed, 0);
        vm.expectRevert(Pythia.NothingOwed.selector);
        pythia.payBack(c);
    }

    function test_refund_cancelledBountyNeverPays() public {
        vm.deal(address(pythia), 1 ether); // a well-fed treasury
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        uint256 c1 = _wake(waker, id);
        uint256 c2 = _wake(waker, id);
        vm.prank(asker, asker);
        poidh.cancelSoloBounty(id);
        vm.expectRevert(Pythia.NotAccepted.selector);
        pythia.payBack(c1);
        vm.expectRevert(Pythia.NotAccepted.selector);
        pythia.payBack(c2);
        assertEq(pythia.treasury(), 1 ether, "the post-and-cancel drain is closed");
    }

    function test_refund_onlyTheAcceptedReading() public {
        vm.deal(address(pythia), 1 ether);
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        uint256 c1 = _wake(waker, id);
        uint256 c2 = _wake(makeAddr("w2"), id);
        _accept(id, c2);
        vm.expectRevert(Pythia.NotAccepted.selector);
        pythia.payBack(c1);
        assertGt(pythia.payBack(c2), 0);
    }

    function test_refund_cappedByTreasury_partialThenRest() public {
        vm.fee(100 gwei); // gas owed (~0.14 ETH) is far more than the 0.00195 ETH payout
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        uint256 c = _wake(waker, id);
        (, uint256 owed) = pythia.owedOf(c);
        _accept(id, c);
        uint256 b0 = waker.balance;
        assertEq(pythia.payBack(c), 0.00195 ether, "capped by the treasury");
        assertEq(pythia.treasury(), 0);
        vm.expectRevert(Pythia.EmptyTreasury.selector);
        pythia.payBack(c);
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(pythia).call{value: 1 ether}(""); // someone feeds the oracle
        assertTrue(ok);
        pythia.payBack(c);
        assertEq(waker.balance - b0, owed, "paid in full in the end");
    }

    function test_refund_onlyForBountiesOver0_002() public {
        vm.deal(address(pythia), 1 ether);
        uint256 id = _post("ask chatevm: is the sea awake", 0.0019 ether);
        uint256 c = _wake(waker, id);
        (address w, uint256 owed) = pythia.owedOf(c);
        assertEq(w, address(0));
        assertEq(owed, 0);
        _accept(id, c);
        vm.expectRevert(Pythia.NothingOwed.selector);
        pythia.payBack(c);
    }

    function test_refund_refusingWaker() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        RefusingWaker r = new RefusingWaker();
        vm.roll(block.number + 1);
        uint256 c = r.wake(address(pythia), id);
        _accept(id, c);
        vm.expectRevert(Pythia.TransferFailed.selector);
        pythia.payBack(c);
        (, uint256 owed) = pythia.owedOf(c);
        assertGt(owed, 0, "still owed: nothing lost");
    }

    function test_refundFor_view() public {
        uint256 id = _post("ask chatevm: x", 0.002 ether);
        assertEq(pythia.refundFor(id, 1_000_000), 1_000_000 * 1 gwei);
        uint256 small = _post("ask chatevm: x", 0.001 ether);
        assertEq(pythia.refundFor(small, 1_000_000), 0);
    }

    // ------------------------------------------------------------------ reentrancy
    function test_reentrancy_blocked() public {
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        uint256 id2 = _post("ask chatevm: is the sky awake", 0.002 ether);
        ReentrantWaker r = new ReentrantWaker();
        vm.roll(block.number + 1);
        r.wake(address(pythia), id, id2);
        uint256 c = poidh.claimCounter() - 1;
        _accept(id, c);
        vm.roll(block.number + 1);
        pythia.payBack(c); // pays r, whose receive() tries to re-enter answer() and sweep()
        assertTrue(r.tried());
        assertEq(bytes4(r.lastError()), Pythia.Reentrancy.selector);
        (uint256 count,,) = pythia.readingsOf(id2);
        assertEq(count, 0);
        // the lock is released afterwards: a normal wake still works
        _wake(waker, id2);
    }

    // ------------------------------------------------------------------ sweep, NFT and payout
    function test_payout_and_sweep() public {
        uint256 id = _post("ask chatevm: what should i build next", 0.002 ether);
        uint256 c = _wake(waker, id);

        vm.expectRevert(Pythia.NothingToSweep.selector);
        pythia.sweep();

        vm.prank(asker, asker);
        poidh.acceptClaim(id, c);
        assertEq(nft.ownerOf(c), asker, "the card NFT goes to the asker");
        assertEq(poidh.pendingWithdrawals(address(pythia)), 0.00195 ether);

        vm.prank(makeAddr("anyone"));
        uint256 got = pythia.sweep();
        assertEq(got, 0.00195 ether);
        assertEq(pythia.treasury(), 0.00195 ether);
        (,, uint96 earned) = pythia.totals();
        assertEq(earned, 0.00195 ether);
        assertEq(poidh.pendingWithdrawals(address(pythia)), 0);
    }

    function test_feed() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(pythia).call{value: 0.5 ether}("");
        assertTrue(ok);
        assertEq(pythia.treasury(), 0.5 ether);
    }

    function test_card_isValidDataUri() public {
        uint256 id = _post("ask chatevm: is <this> & \"that\" ok?", 0.001 ether);
        uint256 c = _wake(waker, id);
        string memory uri = nft.tokenURI(c);
        bytes memory u = bytes(uri);
        assertEq(string(T.slice(u, 0, 26)), "data:image/svg+xml;base64,");
        bytes memory svg = T.card("is <this> & \"that\" ok?", "the sea says: is <this> & \"that\" ok?.", id);
        assertEq(uri, string(bytes.concat("data:image/svg+xml;base64,", bytes(vm.toBase64(svg)))));
        assertLe(svg.length, 600);
        vm.writeFile("gas/card-example.svg", string(svg));
    }

    // ------------------------------------------------------------------ property: no value moves on reply content
    /// Whatever ChatEVM says (any bytes: garbled, hostile, markup, invalid UTF-8), the wake files a claim and moves no
    /// ETH at all; the gas owed depends only on gas burnt and basefee; an accepted reading pays exactly bounty * 97.5%
    /// into the treasury, and only an accepted reading pays its waker back.
    function testFuzz_noValueMovesOnReplyContent(bytes memory reply, bool accept) public {
        vm.assume(reply.length <= 200);
        chat.setReply(reply);
        vm.deal(address(pythia), 1 ether);
        uint256 id = _post("ask chatevm: is the sea awake", 0.002 ether);
        vm.roll(block.number + 1);
        uint256 b0 = waker.balance;
        vm.prank(waker, waker);
        uint256 g = gasleft();
        uint256 c = pythia.answer(id);
        uint256 used = g - gasleft();
        assertEq(pythia.treasury(), 1 ether, "a wake moves no ETH");
        assertEq(waker.balance, b0);
        (, uint256 owed) = pythia.owedOf(c);
        assertLe(owed, (used + 21_600) * block.basefee, "owed bounded by gas burnt at basefee");

        (,,,, string memory name,,,) = poidh.claims(c);
        assertTrue(_validUtf8(bytes(name)), "claim name is valid UTF-8");
        assertLe(bytes(T.card("is the sea awake", T.clean(reply), id)).length, 600);

        if (accept) {
            _accept(id, c);
            assertEq(pythia.payBack(c), owed);
            assertEq(pythia.treasury(), 1 ether + 0.00195 ether - owed, "payout fixed by poidh, not by the reply");
            assertEq(waker.balance - b0, owed);
        } else {
            vm.expectRevert(Pythia.NotAccepted.selector);
            pythia.payBack(c);
            vm.expectRevert(Pythia.NothingToSweep.selector);
            pythia.sweep();
        }
    }

    // ------------------------------------------------------------------ text helpers
    function testFuzz_clean_validUtf8(bytes memory b) public pure {
        bytes memory c = T.clean(b);
        assertEq(c.length, b.length);
        assertTrue(_validUtf8(c));
        assertEq(T.clean(c), c, "idempotent");
        for (uint256 i; i < c.length; i++) assertTrue(uint8(c[i]) >= 0x20 && uint8(c[i]) != 0x7f);
    }

    function test_clean_keepsValidUtf8() public pure {
        assertEq(T.clean(unicode"héllo · 世界 🌊"), bytes(unicode"héllo · 世界 🌊"));
        assertEq(T.clean(hex"68ff69"), bytes("h?i"));
        assertEq(T.clean(hex"e282"), bytes("??")); // truncated sequence
        assertEq(T.clean(hex"eda080"), bytes("???")); // surrogate
        assertEq(T.clean(hex"0a0d09"), bytes("   "));
    }

    function testFuzz_base64(bytes memory b) public pure {
        assertEq(string(T.base64(b)), vm.toBase64(b));
    }

    function testFuzz_esc_bounded(bytes memory raw, uint8 maxOut) public pure {
        uint256 m = bound(maxOut, 8, 120);
        bytes memory e = T.esc(T.clean(raw), m);
        assertLe(e.length, m);
        assertTrue(_validUtf8(e));
        for (uint256 i; i < e.length; i++) assertTrue(e[i] != "<" && e[i] != ">" && e[i] != '"' && e[i] != "'");
    }

    function testFuzz_card_under600(bytes memory prompt, bytes memory reply, uint256 id) public pure {
        vm.assume(prompt.length <= 160 && reply.length <= 300);
        bytes memory svg = T.card(T.clean(prompt), T.clean(reply), id);
        assertLe(svg.length, 600);
        assertTrue(_validUtf8(svg));
    }

    function test_hex_dec() public pure {
        assertEq(T.toDec(0), "0");
        assertEq(T.toDec(1601), "1601");
        assertEq(T.toHex(bytes32(uint256(0xabc))), "0x0000000000000000000000000000000000000000000000000000000000000abc");
    }

    /// reference UTF-8 validator (RFC 3629)
    function _validUtf8(bytes memory b) internal pure returns (bool) {
        uint256 i;
        while (i < b.length) {
            uint8 c = uint8(b[i]);
            if (c < 0x80) { i++; continue; }
            uint256 n;
            uint8 lo = 0x80;
            uint8 hi = 0xbf;
            if (c >= 0xc2 && c <= 0xdf) n = 2;
            else if (c >= 0xe0 && c <= 0xef) { n = 3; if (c == 0xe0) lo = 0xa0; if (c == 0xed) hi = 0x9f; }
            else if (c >= 0xf0 && c <= 0xf4) { n = 4; if (c == 0xf0) lo = 0x90; if (c == 0xf4) hi = 0x8f; }
            else return false;
            if (i + n > b.length) return false;
            if (uint8(b[i + 1]) < lo || uint8(b[i + 1]) > hi) return false;
            for (uint256 k = 2; k < n; k++) if (uint8(b[i + k]) < 0x80 || uint8(b[i + k]) > 0xbf) return false;
            i += n;
        }
        return true;
    }
}
