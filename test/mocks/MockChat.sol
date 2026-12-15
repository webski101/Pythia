// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

import {IChatModel} from "../../src/interfaces/IChatModel.sol";

/// @notice Stand-in for ChatEVM with the same revert shape: Error("too long") when the prompt is over its word
///         window or 160 bytes; any other failure is a different revert. Replies are configurable.
contract MockChat is IChatModel {
    uint256 public maxWords = 12;
    bytes public fixedReply;
    bool public useFixed;
    bool public failOther;
    uint256 public burn; // extra loop iterations to make a reply cost gas

    function set(uint256 maxWords_, bool failOther_, uint256 burn_) external {
        maxWords = maxWords_;
        failOther = failOther_;
        burn = burn_;
    }

    function setReply(bytes calldata r) external {
        fixedReply = r;
        useFixed = true;
    }

    function chat(bytes calldata prompt) external view returns (Answer memory) {
        return this.replay(prompt, keccak256(abi.encode(block.number, msg.sender)));
    }

    function replay(bytes calldata prompt, bytes32 seed) external view returns (Answer memory a) {
        if (prompt.length > 160) revert("too long");
        uint256 w;
        bool inWord;
        for (uint256 i; i < prompt.length; i++) {
            bool sp = prompt[i] == 0x20 || prompt[i] == 0x09 || prompt[i] == 0x0a || prompt[i] == 0x0d;
            if (sp) inWord = false;
            else if (!inWord) { inWord = true; w++; }
        }
        if (w > maxWords) revert("too long");
        if (failOther) revert("oracle");
        bytes32 h = seed;
        for (uint256 i; i < burn; i++) h = keccak256(abi.encode(h));
        a.read = prompt;
        a.reply = useFixed ? fixedReply : bytes.concat("the sea says: ", prompt, ".");
        a.seed = seed;
    }

    function card() external pure returns (string memory) {
        return '{"name":"MockChat"}';
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == 0x01ffc9a7 || id == type(IChatModel).interfaceId;
    }
}

/// @notice A waker that refuses ETH: the refund must fail quietly and leave the treasury untouched.
contract RefusingWaker {
    function wake(address pythia, uint256 id) external returns (uint256) {
        (bool ok, bytes memory r) = pythia.call(abi.encodeWithSignature("answer(uint256)", id));
        require(ok, "wake failed");
        return abi.decode(r, (uint256));
    }

    receive() external payable {
        revert("no thanks");
    }
}

/// @notice A waker whose receive() tries to re-enter Pythia while its gas is being paid back.
contract ReentrantWaker {
    address public pythia;
    uint256 public target;
    bytes public lastError;
    bool public tried;

    function wake(address pythia_, uint256 id, uint256 reenterId) external {
        pythia = pythia_;
        target = reenterId;
        (bool ok,) = pythia_.call(abi.encodeWithSignature("answer(uint256)", id));
        require(ok, "wake failed");
    }

    receive() external payable {
        if (tried) return;
        tried = true;
        (bool ok, bytes memory err) = pythia.call(abi.encodeWithSignature("answer(uint256)", target));
        require(!ok, "re-entry must fail");
        lastError = err;
        (ok, err) = pythia.call(abi.encodeWithSignature("sweep()"));
        require(!ok, "re-entry into sweep must fail");
    }
}
