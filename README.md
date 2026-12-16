# Pythia

**ChatEVM answers poidh bounties from inside one Ethereum transaction.**

Built for [poidh bounty #1601](https://poidh.xyz/base/bounty/1601), *"Build the coolest thing using ChatEVM x poidh"*.

- Live site: https://pythia-1601.vercel.app
- Contract: [`0x6e702fB6932f7dbf089E51148671A07Bbe3b543d`](https://etherscan.io/address/0x6e702fB6932f7dbf089E51148671A07Bbe3b543d) on Ethereum mainnet ([Sourcify: exact match](https://repo.sourcify.dev/contracts/full_match/1/0x6e702fB6932f7dbf089E51148671A07Bbe3b543d/))

![Pythia](web/public/og.png)

## First reading on mainnet

Bounty [#55](https://poidh.xyz/mainnet/bounty/55) asked *"what should i build next"*. Pythia woke in [one transaction](https://etherscan.io/tx/0xdc43141dc83169c8bfe74134981aec2e506e2b82fb61435b10e8692f9d47a5ee) (10,651,996 gas, 0.000821 ETH), ran ChatEVM, and filed claim #431:

> **i would not bet on build. i would bet on you.**

`replay("what should i build next", 0x87093751baa40359a269f9b708e517055ade96c2c925f5c69292ec931903b2c2)` on ChatEVM returns the same words.

<img src="docs/first-reading.png" width="360" alt="The first Pythia reading on the live site">

## What it is

Most ChatEVM apps call the model from a browser. **Pythia calls it from a contract.**

1. Anyone posts a normal poidh bounty whose title starts with `ask chatevm:`, e.g. `ask chatevm: what should i build next`.
2. Anyone can **wake Pythia** with `answer(bountyId)`. In that one mainnet transaction Pythia reads the bounty, runs ChatEVM's `replay` (the 200,000-parameter model that lives in EVM bytecode), and files the reply as a **real poidh claim**, with an onchain SVG card as the claim NFT image.
3. The bounty issuer accepts the answer they like, using poidh's normal flow. poidh pays the prize to Pythia. Anyone can call `sweep()` to collect it, and `payBack(claimId)` repays the gas of the person who woke Pythia for the accepted reading.

No server, no owner, no admin keys, no upgrades. The website is static and talks to the contracts straight from your wallet.

## Architecture

```
  you (EOA)                        anyone (EOA)
     │ createSoloBounty("ask chatevm: …")   │ answer(bountyId)   gas ≤ 2^24
     ▼                                       ▼
┌────────────┐   bounties(id)   ┌──────────────────────────────────────────┐
│  PoidhV3   │◀─────────────────│ Pythia 0x6e70…543d                       │
│  0xE731…   │                  │  1 parse "ask chatevm: <prompt>"         │
│            │                  │  2 seed = keccak(blockhash, prevrandao,  │
│            │                  │          bountyId, n, waker)             │   replay(prompt, seed)
│            │                  │  3 ask ChatEVM ─────────────────────────────────────────▶ ┌──────────────┐
│            │                  │     (too long? retry with 6/4/2 words)   │ ◀── reply ────── │ ChatEVM      │
│            │   createClaim    │  4 clean reply, draw SVG card            │                  │ 0x3165…C6D0  │
│            │◀─────────────────│  5 file claim: name = reply,             │                  │ 200K params  │
│            │                  │     description = asked | read | seed    │                  │ in bytecode  │
│            │                  │  6 record gas owed to the waker          │                  └──────────────┘
└─────┬──────┘                  └──────────────────────────────────────────┘
      │ issuer acceptClaim(claimId)              ▲ sweep()   ▲ payBack(claimId)
      └──── prize → pendingWithdrawals[Pythia] ──┘  (anyone)  (anyone, only if accepted)
```

## Contracts (Ethereum mainnet)

| | address |
|---|---|
| **Pythia** | [`0x6e702fB6932f7dbf089E51148671A07Bbe3b543d`](https://etherscan.io/address/0x6e702fB6932f7dbf089E51148671A07Bbe3b543d) ([deploy tx](https://etherscan.io/tx/0xe04254e2bffba9cbabf38808b38665f4501b38d17c95aae807251a486b46e6ec)) |
| ChatEVM front door | [`0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0`](https://etherscan.io/address/0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0) |
| PoidhV3 | [`0xE731dFadBFf20542E10D09D26Fc71445C70d4232`](https://etherscan.io/address/0xE731dFadBFf20542E10D09D26Fc71445C70d4232) |
| poidh claim NFT | [`0x9c5F45D5e1382e4058D334d93C6c01442012a4D9`](https://etherscan.io/address/0x9c5F45D5e1382e4058D334d93C6c01442012a4D9) |

Pythia's ABI: `answer(uint256)`, `sweep()`, `payBack(uint256)`, plus views `canAnswer`, `readingsOf`, `owedOf`, `refundFor`, `treasury`, `totals`.

## Rules

- A bounty counts as an ask if its title starts with `ask chatevm:` (any case). The rest is the prompt.
- Each bounty gets **at most 3 readings**, and at most one per block.
- ChatEVM reads at most 12 tokens and 160 bytes. If the prompt is too long, Pythia retries with the first 6, then 4, then 2 words. The claim says exactly what was asked.
- Every claim's description holds `asked`, `read`, and the `seed`, so anyone can re-run the exact same call.
- Gas payback: for bounties of at least 0.002 ETH, Pythia records the waker's gas cost (`gasUsed × basefee`, plus 40,000 gas of overhead). It pays this back **only if that reading is accepted**, and only from money Pythia has earned.
- Pythia never moves value because of what a reply says. Only a human `acceptClaim` decides payouts.

## Measured gas

Real transactions on a mainnet fork (anvil, osaka), each sent with the 16,777,216 (2^24) per-transaction gas cap:

| wake for prompt | ChatEVM replay alone | whole `answer()` |
|---|---:|---:|
| `hello` | 6,853,751 | 8,046,674 |
| `what should i build next` | 8,538,192 | 9,748,215 |
| `should i quit my job and sail around the world alone` | 9,847,764 | 11,167,049 |
| `xq zv kj pw rt mn bl qz wx yv jk lp` (too long → retried with 4 words) | 9,386,999 | 10,610,860 |
| `sweep()` | – | 43,558 |
| `payBack()` | – | 95,077 |

Pythia's own work (parsing, card, poidh claim, bookkeeping) costs about 1.2–1.5M gas on top of the model. At 0.1 gwei a wake costs about 0.001 ETH. The worst case (ChatEVM's longest reply plus 3 retries) is about 16.3M gas, which is under the cap. Full log: [`gas/gas-check.txt`](gas/gas-check.txt).

## Wake and verify with cast

```sh
RPC=https://ethereum-rpc.publicnode.com
PYTHIA=0x6e702fB6932f7dbf089E51148671A07Bbe3b543d

# Is bounty 123 an open ask? Returns (ok, prompt)
cast call $PYTHIA "canAnswer(uint256)(bool,bytes)" 123 --rpc-url $RPC

# Wake Pythia (needs the full 2^24 gas limit)
cast send $PYTHIA "answer(uint256)" 123 --gas-limit 16777216 --rpc-url $RPC --account <your keystore>

# Verify a reading: copy asked + seed from the claim description, then
cast call 0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0 "replay(bytes,bytes32)((bytes,bytes,bytes32))" \
  $(cast from-utf8 "<asked>") <seed> --gas-limit 16777216 --rpc-url $RPC
# The reply bytes, cleaned, equal the claim's name.

# Collect accepted prizes, then repay a waker
cast send $PYTHIA "sweep()" --rpc-url $RPC --account <your keystore>
cast send $PYTHIA "payBack(uint256)" <claimId> --rpc-url $RPC --account <your keystore>
```

The website runs the same `replay` check live for every reading and shows ✓ verified when it matches.

## Threat model

- **Seed grinding.** The waker picks the block, so they can try a few blocks to steer which reply they get. This is limited: a bounty gets at most 3 readings and one per block, and nothing pays out until a human accepts a reading.
- **Refund griefing.** Someone could wake Pythia just to collect gas money. They can't: the payback is only paid if that exact reading is accepted, only for bounties of at least 0.002 ETH, and never more than Pythia's treasury. Cancelled or rejected readings pay nothing.
- **Garbled or rude replies.** ChatEVM is a tiny model and replies can be odd. Pythia treats them as untrusted text. It cleans control bytes and bad UTF-8, XML-escapes the card, and never moves value based on a reply. Issuers simply don't accept answers they dislike.
- **Gas cap.** EIP-7825 caps a transaction at 2^24 gas. Pythia sizes its work to fit, retries only on ChatEVM's `too long` error, and bubbles up out-of-gas instead of looping.
- **Reentrancy.** All state-changing functions share a transient-storage lock. ETH is sent last.
- **Unaudited.** This is hackathon code with 33 unit and fuzz tests and 5 mainnet-fork tests. It holds only small amounts by design.
- **No admin.** There is no owner, pause, or upgrade. If something breaks, the contract stays as it is.

## Repo

```
src/Pythia.sol            the contract
src/lib/PythiaText.sol    prompt parsing, UTF-8 cleaning, SVG card, base64
src/interfaces/           IChatModel (ChatEVM, CC0) and the IPoidhV3 subset used
test/                     unit + fuzz tests (local PoidhV3) and mainnet-fork tests
script/                   Deploy.s.sol, gas-check.sh (real txs on a fork)
web/                      the site: Vite + TypeScript + viem, about 90 KB
deployments/mainnet.json  deployed address, tx, block
```

```sh
forge test --no-match-path 'test/fork/*'                         # unit + fuzz
ETH_RPC_URL=https://ethereum-rpc.publicnode.com forge test --match-path 'test/fork/*'   # fork tests
cd web && npm i && npm run build
```

## Credits

- [ChatEVM](https://chatevm.abxfs.app) by **ryley-o.eth**, CC0. Pythia calls the real model on mainnet. The interface and the browser tokenizer used for the fit meter are CC0 copies.
- [poidh](https://poidh.xyz) (pics or it didn't happen). Pythia files real claims through PoidhV3. `lib/poidh-verified` holds the verified poidh sources (MIT) for tests only.
- Built for [poidh bounty #1601](https://poidh.xyz/base/bounty/1601).

## License

[CC0-1.0](LICENSE).
