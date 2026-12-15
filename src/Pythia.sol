// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

import {IChatModel} from "./interfaces/IChatModel.sol";
import {IPoidhV3} from "./interfaces/IPoidhV3.sol";
import {PythiaText as T} from "./lib/PythiaText.sol";

/// @title Pythia
/// @notice ChatEVM answers poidh bounties from inside one Ethereum transaction.
///         Anyone can wake Pythia on a poidh bounty named "ask chatevm: <question>". In that one transaction Pythia reads
///         the bounty onchain, runs ChatEVM (a 200K-parameter model that lives in EVM bytecode) and files the reply as a
///         real poidh claim, with an SVG card as its NFT. If the bounty's issuer accepts the reading, the payout lands in
///         Pythia's treasury, and the treasury pays back the gas of the waker whose reading was accepted.
///
///         No owner, no admin, no upgrade, no server. Built for poidh bounty #1601 (https://poidh.xyz/base/bounty/1601).
///         ChatEVM by ryley-o.eth (https://chatevm.abxfs.app, CC0). poidh (https://poidh.xyz).
///
/// @dev    Rule kept from ChatEVM's whitepaper: a reply is untrusted text, so nothing here moves value because of what a
///         reply says. Humans (the bounty issuer) decide payouts. A waker's gas (basefee only) is recorded at the wake and
///         paid back only once a human accepts that reading: nobody can drain the treasury by waking Pythia on bounties
///         they then cancel.
contract Pythia {
    // ------------------------------------------------------------------ immutable wiring (set once, no admin)
    IChatModel public immutable CHAT;
    IPoidhV3 public immutable POIDH;

    uint256 public constant MAX_READINGS = 3; // per bounty
    uint256 public constant MIN_REFUND_BOUNTY = 0.002 ether; // refunds only for bounties at least this large
    uint256 public constant REFUND_OVERHEAD = 40_000; // intrinsic gas, calldata and the record write, not seen by gasleft()
    bytes32 private constant TOO_LONG = keccak256("too long");

    /// @notice Where the claim description sends people (the app). Set at deploy, never changes.
    string public link;

    // ------------------------------------------------------------------ state
    /// @dev One slot per bounty: how many readings, the block of the last one, and their claim ids.
    struct Book {
        uint8 count;
        uint64 lastBlock;
        uint56 c0;
        uint56 c1;
        uint56 c2;
    }

    struct Totals {
        uint64 readings; // readings filed
        uint96 refunded; // wei paid back to wakers of accepted readings
        uint96 earned; // wei swept in from poidh payouts
    }

    /// @dev What a waker is owed for one reading, paid when that reading is accepted. One slot.
    struct Owed {
        address waker;
        uint96 amount;
    }

    mapping(uint256 bountyId => Book) private _books;
    mapping(uint256 claimId => Owed) private _owed;
    Totals public totals;
    uint256 private constant _LOCK_SLOT = 0x9e5c5e1f2d3b4a59c8f7e6d5c4b3a29180f7e6d5c4b3a2918070605040302010;

    // ------------------------------------------------------------------ events / errors
    event Reading(
        uint256 indexed bountyId, uint256 indexed claimId, address indexed waker, bytes32 seed, bytes prompt, bytes reply
    );
    event GasOwed(uint256 indexed claimId, address indexed waker, uint256 amount);
    event Refunded(uint256 indexed claimId, address indexed waker, uint256 amount);
    event Swept(uint256 amount);
    event Fed(address indexed from, uint256 amount);

    error NotAnAsk();
    error ReadingsCapped();
    error AlreadyReadThisBlock();
    error PromptTooLong();
    error ModelFailed(bytes data);
    error NothingToSweep();
    error NothingOwed();
    error NotAccepted();
    error EmptyTreasury();
    error TransferFailed();
    error Reentrancy();

    constructor(IChatModel chat_, IPoidhV3 poidh_, string memory link_) {
        CHAT = chat_;
        POIDH = poidh_;
        link = link_;
    }

    modifier nonReentrant() {
        uint256 slot = _LOCK_SLOT;
        bool locked;
        assembly { locked := tload(slot) }
        if (locked) revert Reentrancy();
        assembly { tstore(slot, 1) }
        _;
        assembly { tstore(slot, 0) }
    }

    // ------------------------------------------------------------------ wake

    /// @notice Wake Pythia on a poidh bounty named "ask chatevm: ...". Files ChatEVM's reply as a poidh claim.
    ///         Give it a gas limit of 16,777,216: ChatEVM alone can use 14.6M.
    /// @return claimId the poidh claim id of this reading
    function answer(uint256 bountyId) external nonReentrant returns (uint256 claimId) {
        uint256 gasStart = gasleft();

        (,, string memory name,, uint256 amount,,,) = POIDH.bounties(bountyId);
        (bool ok, bytes memory prompt) = T.parse(bytes(name));
        if (!ok) revert NotAnAsk();

        bytes32 seed;
        (claimId, seed) = _book(bountyId);
        _file(bountyId, claimId, prompt, seed);
        if (amount >= MIN_REFUND_BOUNTY) {
            // basefee only, never gasprice: the tip is the waker's own choice
            uint256 owed = (gasStart - gasleft() + REFUND_OVERHEAD) * block.basefee;
            _owed[claimId] = Owed(msg.sender, uint96(owed));
            emit GasOwed(claimId, msg.sender, owed);
        }
    }

    /// @dev Checks the cap and the one-reading-per-block rule, derives the seed, and records the reading
    ///      (effects before the model call and the claim; the whole wake reverts if either fails).
    function _book(uint256 bountyId) internal returns (uint256 claimId, bytes32 seed) {
        Book memory b = _books[bountyId];
        if (b.count >= MAX_READINGS) revert ReadingsCapped();
        if (b.lastBlock >= block.number) revert AlreadyReadThisBlock();

        seed = keccak256(abi.encode(blockhash(block.number - 1), block.prevrandao, bountyId, uint256(b.count), msg.sender));

        claimId = POIDH.claimCounter();
        if (b.count == 0) b.c0 = uint56(claimId);
        else if (b.count == 1) b.c1 = uint56(claimId);
        else b.c2 = uint56(claimId);
        b.count += 1;
        b.lastBlock = uint64(block.number);
        _books[bountyId] = b;
        totals.readings += 1;
    }

    /// @dev Runs ChatEVM and files its reply as a poidh claim (Pythia is the claimant; poidh mints the card NFT into escrow).
    function _file(uint256 bountyId, uint256 claimId, bytes memory prompt, bytes32 seed) internal {
        (bytes memory asked, IChatModel.Answer memory a) = _ask(prompt, seed);
        bytes memory reply = T.clean(a.reply);
        if (reply.length == 0) reply = "...";
        POIDH.createClaim(
            bountyId, string(reply), _description(asked, T.clean(a.read), seed), T.cardURI(asked, reply, bountyId)
        );
        emit Reading(bountyId, claimId, msg.sender, seed, asked, a.reply);
    }

    /// @dev Ask ChatEVM with the full prompt, then its first 6, 4 and 2 words. Only a "too long" revert retries;
    ///      anything else (out of gas included) reverts the whole wake, so no gas is wasted on hopeless retries.
    function _ask(bytes memory prompt, bytes32 seed)
        internal
        view
        returns (bytes memory asked, IChatModel.Answer memory a)
    {
        uint256 words = T.wordCount(prompt);
        uint8[4] memory ladder = [0, 6, 4, 2]; // 0 = the whole prompt
        for (uint256 i; i < 4; i++) {
            uint256 n = ladder[i];
            if (n == 0) {
                if (words > 12 || prompt.length > 160) continue; // cannot fit 12 tokens / 160 bytes: skip a sure revert
                asked = prompt;
            } else {
                if (n >= words) continue; // the same prompt (or shorter) was already tried
                asked = T.firstWords(prompt, n);
            }
            try CHAT.replay(asked, seed) returns (IChatModel.Answer memory ans) {
                return (asked, ans);
            } catch Error(string memory reason) {
                if (keccak256(bytes(reason)) != TOO_LONG) revert ModelFailed(bytes(reason));
            } catch (bytes memory data) {
                assembly { revert(add(data, 32), mload(data)) } // out of gas and the like: bubble up as it came
            }
        }
        revert PromptTooLong();
    }

    function _description(bytes memory asked, bytes memory read, bytes32 seed) internal view returns (string memory) {
        return string(
            bytes.concat(
                "pythia v1 | asked: ",
                asked,
                " | read: ",
                read,
                " | seed: ",
                bytes(T.toHex(seed)),
                " | verify: replay(asked, seed) on ChatEVM 0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0 | ",
                bytes(link)
            )
        );
    }

    // ------------------------------------------------------------------ treasury

    /// @notice Pull accepted bounty payouts from poidh into Pythia's treasury. Anyone can call it.
    function sweep() external nonReentrant returns (uint256 amount) {
        if (POIDH.pendingWithdrawals(address(this)) == 0) revert NothingToSweep();
        amount = _sweep();
    }

    /// @notice Once a reading is accepted, pay its waker back the gas recorded at the wake (capped by the treasury).
    ///         Anyone can call it; the ETH always goes to the waker. Sweeps pending payouts first.
    function payBack(uint256 claimId) external nonReentrant returns (uint256 paid) {
        Owed memory o = _owed[claimId];
        if (o.amount == 0) revert NothingOwed();
        (,,,,,,, bool accepted) = POIDH.claims(claimId);
        if (!accepted) revert NotAccepted();
        if (POIDH.pendingWithdrawals(address(this)) != 0) _sweep();

        paid = o.amount;
        uint256 bal = address(this).balance;
        if (paid > bal) paid = bal;
        if (paid == 0) revert EmptyTreasury();

        _owed[claimId].amount = o.amount - uint96(paid); // a partial payment leaves the rest owed
        totals.refunded += uint96(paid);
        emit Refunded(claimId, o.waker, paid);
        (bool sent,) = o.waker.call{value: paid}("");
        if (!sent) revert TransferFailed();
    }

    function _sweep() internal returns (uint256 amount) {
        uint256 before = address(this).balance;
        POIDH.withdraw();
        amount = address(this).balance - before;
        totals.earned += uint96(amount);
        emit Swept(amount);
    }

    /// @notice Feed the oracle: anyone can send ETH. It pays back the gas of future wakers.
    receive() external payable {
        if (msg.sender != address(POIDH)) emit Fed(msg.sender, msg.value);
    }

    // ------------------------------------------------------------------ views

    function treasury() external view returns (uint256) {
        return address(this).balance;
    }

    /// @notice How many readings a bounty has, the block of the last one, and their poidh claim ids.
    function readingsOf(uint256 bountyId) external view returns (uint256 count, uint256 lastBlock, uint256[] memory claimIds) {
        Book memory b = _books[bountyId];
        count = b.count;
        lastBlock = b.lastBlock;
        claimIds = new uint256[](count);
        if (count > 0) claimIds[0] = b.c0;
        if (count > 1) claimIds[1] = b.c1;
        if (count > 2) claimIds[2] = b.c2;
    }

    /// @notice Is this bounty one Pythia can answer right now? (name prefix, cap, block). Cheap; does not run the model.
    function canAnswer(uint256 bountyId) external view returns (bool ok, bytes memory prompt) {
        (,, string memory name,,,,,) = POIDH.bounties(bountyId);
        (ok, prompt) = T.parse(bytes(name));
        Book memory b = _books[bountyId];
        if (b.count >= MAX_READINGS || b.lastBlock >= block.number) ok = false;
    }

    /// @notice The gas a wake of `bountyId` that burns `gasUsed` would be owed at this block's basefee
    ///         (paid back if and when that reading is accepted).
    function refundFor(uint256 bountyId, uint256 gasUsed) external view returns (uint256) {
        (,,,, uint256 amount,,,) = POIDH.bounties(bountyId);
        if (amount < MIN_REFUND_BOUNTY) return 0;
        return gasUsed * block.basefee;
    }

    /// @notice Who woke Pythia for a reading, and the gas still owed to them (0 once paid back, or if not eligible).
    function owedOf(uint256 claimId) external view returns (address waker, uint256 amount) {
        Owed memory o = _owed[claimId];
        return (o.waker, o.amount);
    }
}
