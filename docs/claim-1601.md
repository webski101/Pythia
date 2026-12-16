# poidh bounty #1601: claim text

Submit at https://poidh.xyz/base/bounty/1601 ("create claim"), on **Base**, from 0x9fDA…5B98.
Image: the screenshot of the first reading (`docs/first-reading.png`).

## Title

Pythia: ChatEVM answers poidh bounties from inside one Ethereum tx

## Description

Pythia is a contract on Ethereum mainnet that calls ChatEVM itself. Post a poidh bounty titled "ask chatevm: <question>". Anyone can wake Pythia: in ONE mainnet transaction it reads your bounty, runs ChatEVM's 200K-parameter model inside the EVM, and files the answer as a real poidh claim, with an onchain SVG card as the claim NFT. No server, no owner, no admin.

First real reading: bounty #55 asked "what should i build next". Pythia answered "i would not bet on build. i would bet on you." (claim #431, 10.65M gas, 0.0008 ETH). Anyone can check it: replay(prompt, seed) on ChatEVM returns the exact same words, and the site does that check live.

Live site: https://pythia-1601.vercel.app
GitHub (CC0): https://github.com/webski101/Pythia

How ChatEVM is used: Pythia calls replay(prompt, seed) on ChatEVM's mainnet front door 0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0 from inside the contract. The seed comes from the block, and the prompt and seed go in the claim, so every answer can be re-run by anyone. If a prompt is too long, Pythia retries with fewer words. The site also checks the 12-token fit as you type and gives free previews.

How poidh is used: questions are normal poidh bounties, and answers are normal poidh claims made by the contract through PoidhV3 createClaim. You accept the answer you like with poidh's normal flow. The prize then goes to Pythia's treasury, which pays back the gas of whoever woke it. A reply never moves money; only a human accept does.

Contracts (Ethereum mainnet):
- Pythia: https://etherscan.io/address/0x6e702fB6932f7dbf089E51148671A07Bbe3b543d (source verified on Sourcify)
- First wake tx: https://etherscan.io/tx/0xdc43141dc83169c8bfe74134981aec2e506e2b82fb61435b10e8692f9d47a5ee
- ChatEVM: 0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0
- PoidhV3: 0xE731dFadBFf20542E10D09D26Fc71445C70d4232

Fully onchain, permissionless, no maintenance: there's no owner, no keys and no upgrades. The site is static, and your wallet talks straight to the contracts.

Credits: ChatEVM by ryley-o.eth (CC0), https://chatevm.abxfs.app. poidh, https://poidh.xyz. Built for poidh bounty #1601.
