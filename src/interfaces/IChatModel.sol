// SPDX-License-Identifier: CC0-1.0
// Copied verbatim from ChatEVM verified source (Sourcify full match, 0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0), CC0-1.0, by ryley-o.eth.
pragma solidity ^0.8.20;

/// @dev ERC-165, the standard way for a contract to say which interfaces it implements (https://eips.ethereum.org/EIPS/eip-165).
interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title IChatModel
/// @notice The smallest interface an on-chain chat model needs, so that one front end, one contract or one person can talk to any of them.
///         A model is a contract that turns a prompt into a reply and holds all of its own weights: no server, no oracle service, no off-chain part.
///
///         Three functions, all `view`:
///           `chat`    ask the model right now. The chain (block, caller) is its source of randomness.
///           `replay`  ask again with the same randomness, and get the same reply, today and in ten years: `replay(prompt, a.seed)` equals `chat(prompt)` whenever `a = chat(prompt)`.
///           `card`    the model describes itself: a JSON object (see below).
///
///         The model reads nothing but the prompt and the seed: no mood, no clock, no hidden conditioning.
///         Everything is `view`: it costs nothing to ask from a browser (`eth_call`) or a script, and a contract can call it inside its own transaction and pay for the gas, like any other call.
///         A model also implements ERC-165: `supportsInterface(type(IChatModel).interfaceId)` is how a front end recognises one (the id is the XOR of the selectors of `chat`, `replay` and `card`: 0x1086fc89).
///
///         `card()` returns a JSON object. Keys a front end reads (all optional except name): "name", "version", "description", "license", "maxPromptBytes" (what `chat` accepts),
///         "gas" ({"typical": n, "max": n, "advise": n}: what a call uses here, and the gas limit worth giving it; advice only, nothing in the interface depends on it), "model" (free-form facts: parameters, architecture), "links".
///
///         A model SHOULD revert with a short reason string when it cannot answer (for example "too long") and MUST NOT change state. It MAY give different replies in different blocks or to different callers,
///         but `replay` MUST be a pure function of (prompt, seed) and the model's own immutable code. That includes the gas it is given: with too little gas a call runs out and reverts, which is fine,
///         but a model MUST NEVER return a different answer because it had less gas: its engine does not look at gas at all (ChatEVM's has no gas check anywhere), so a call either completes with the one answer
///         or runs out and reverts, and a front end sets a safe gas limit. The interface fixes no gas number: how much a call needs depends on the chain and its gas schedule, which is why `card()` only advises.
interface IChatModel is IERC165 {
    struct Answer {
        bytes read;      // the prompt as the model understood it (normalised: lower-cased, cleaned); may be the prompt itself
        bytes reply;     // the reply (UTF-8 text)
        bytes32 seed;    // the randomness this reply used
    }

    function chat(bytes calldata prompt) external view returns (Answer memory);
    function replay(bytes calldata prompt, bytes32 seed) external view returns (Answer memory);
    function card() external view returns (string memory);
}
