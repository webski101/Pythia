import { bytesToHex, decodeErrorResult, encodeAbiParameters, encodeFunctionData, formatEther, hexToBytes, keccak256, parseEther, type Hex } from 'viem'
import {
  CHAT, GAS_CAP, NFT, POIDH, PYTHIA, RPCS, abis, chatAbi, connect, getCustomRpc, injected, multi, pickRpc, poidhAbi,
  pythiaAbi, read, request, rpc, sendTx, setCustomRpc, waitTx, wallet, RpcError,
} from './chain'
import { PREFIX, claimName, parseDesc, parsePrompt, predictAsked, tok, utf8, wordCount } from './text'

// ------------------------------------------------------------------ tiny DOM helpers
const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T
type Kid = Node | string | null | undefined | false
function h(tag: string, attrs: Record<string, any> = {}, ...kids: Kid[]): HTMLElement {
  const el = document.createElement(tag)
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue
    if (k === 'class') el.className = v
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v)
    else el.setAttribute(k, String(v))
  }
  for (const c of kids) if (c != null && c !== false) el.append(c)
  return el
}
const link = (href: string, text: string) => h('a', { href, target: '_blank', rel: 'noopener' }, text)
const short = (a: string) => a.slice(0, 6) + '…' + a.slice(-4)
const eth = (wei: bigint, d = 5) => {
  const s = formatEther(wei)
  const [i, f = ''] = s.split('.')
  const t = f.slice(0, d).replace(/0+$/, '')
  return t ? `${i}.${t}` : i
}
const txLink = (hash: string) => link(`https://etherscan.io/tx/${hash}`, short(hash) + ' ↗')
const bountyUrl = (id: bigint | number) => `https://poidh.xyz/mainnet/bounty/${id}`
let toastTimer: number | undefined
function toast(msg: string, err = false) {
  const t = $('toast')
  t.textContent = msg
  t.className = 'show' + (err ? ' err' : '')
  clearTimeout(toastTimer)
  toastTimer = window.setTimeout(() => (t.className = ''), err ? 7000 : 4000)
}

// ------------------------------------------------------------------ errors in plain words
const MESSAGES: Record<string, string> = {
  NotAnAsk: "this bounty's title doesn't start with “ask chatevm:”",
  ReadingsCapped: 'this ask already has its 3 readings',
  AlreadyReadThisBlock: 'someone just woke Pythia on this ask: try again in a few seconds',
  PromptTooLong: 'too long for ChatEVM, even cut to 2 words',
  ModelFailed: 'ChatEVM could not answer this one',
  NothingToSweep: 'nothing to sweep yet',
  NothingOwed: 'nothing owed for this reading',
  NotAccepted: 'this reading has not been accepted',
  EmptyTreasury: "the treasury is empty right now: it fills when answers are accepted (or someone feeds it)",
  TransferFailed: "the waker's address refused the ETH",
  BountyClosed: 'this bounty is closed', BountyClaimed: 'this bounty already paid out', VotingOngoing: 'this bounty is in a vote',
  BountyNotFound: 'no such bounty', MinimumBountyNotMet: 'poidh needs at least 0.001 ETH',
  ContractsCannotCreateBounties: 'poidh only lets regular wallets (not smart-contract wallets) post bounties',
  IssuerCannotClaim: 'the bounty issuer cannot claim',
}
const errorAbi = [...pythiaAbi, ...poidhAbi]
function explain(e: any): string {
  const code = e?.code ?? e?.data?.code
  if (code === 4001 || /user (rejected|denied)/i.test(e?.message || '')) return 'you cancelled in your wallet'
  if (e?.message === 'NO_WALLET') return noWalletText()
  if (e?.message === 'WRONG_NETWORK') return 'switch your wallet to Ethereum mainnet and try again'
  const data: Hex | undefined = typeof e?.data === 'string' ? e.data : typeof e?.data?.data === 'string' ? e.data.data : undefined
  if (data && data.length >= 10) {
    try {
      const d = decodeErrorResult({ abi: errorAbi, data })
      return MESSAGES[d.errorName] || d.errorName
    } catch {
      if (data.startsWith('0x08c379a0')) return 'reverted: ' + new TextDecoder().decode(hexToBytes(('0x' + data.slice(138)) as Hex)).replace(/\0+$/, '')
    }
  }
  const m: string = e?.message || String(e)
  if (/too long/i.test(m)) return MESSAGES.PromptTooLong
  if (/insufficient funds/i.test(m)) return 'not enough ETH in your wallet for gas'
  if (/gas/i.test(m) && /cap|limit|exceed/i.test(m)) return 'this RPC caps gas below 16,777,216: add a custom RPC at the bottom of the page'
  return m.length > 160 ? m.slice(0, 160) + '…' : m
}
function noWalletText() {
  return 'No wallet found. On a phone, open this page inside your wallet app’s browser (MetaMask, Rabby, Coinbase Wallet…).'
}

// ------------------------------------------------------------------ RPC status
function showRpc() {
  const line = $('rpcline')
  line.textContent = rpc.url ? `rpc: ${new URL(rpc.url).host} ✓ (16.7M-gas calls ok)` : 'rpc: none working'
  const log = $('rpc-log')
  log.hidden = !rpc.tried.length
  log.textContent = rpc.tried.map((t) => `${t.ok ? '✓' : '✗'} ${new URL(t.url).host}${t.why ? ' · ' + t.why : ''}`).join('\n')
}

// ------------------------------------------------------------------ wallet button
function showWallet() {
  const b = $('connect') as HTMLButtonElement
  if (wallet.account) b.textContent = (wallet.chainId === '0x1' ? '● ' : '⚠ wrong network · ') + short(wallet.account)
  else b.textContent = 'connect wallet'
}
addEventListener('wallet', showWallet)
$('connect').addEventListener('click', async () => {
  if (!injected()) return showNoWallet()
  try { await connect() } catch (e) { toast(explain(e), true) }
})
function showNoWallet() {
  const here = location.host + location.pathname
  toast(noWalletText(), true)
  if (/Android|iPhone|iPad/i.test(navigator.userAgent)) location.href = `https://metamask.app.link/dapp/${here}`
}

// ------------------------------------------------------------------ hero counters
async function loadStats() {
  const [t, bal, pending] = await Promise.all([
    read(pythiaAbi, PYTHIA, 'totals'),
    request('eth_getBalance', [PYTHIA, 'latest']).then(BigInt),
    read(poidhAbi, POIDH, 'pendingWithdrawals', [PYTHIA]),
  ])
  $('s-readings').textContent = String(t[0])
  $('s-earned').textContent = eth(t[2] + (pending as bigint))
  $('s-treasury').textContent = eth(bal)
  $('s-refunded').textContent = eth(t[1])
  const line = $('sweepline')
  line.replaceChildren()
  if ((pending as bigint) > 0n) {
    line.append(`${eth(pending)} ETH of accepted payouts waiting in poidh · `,
      h('button', { class: 'btn small', onclick: () => run('sweep', encodeFunctionData({ abi: pythiaAbi, functionName: 'sweep' }), 200_000n) }, 'sweep() into the treasury'))
  }
  return Number(t[0])
}

// ------------------------------------------------------------------ the feed
type Reading = { cid: bigint; claim: any; uri?: string; owed?: readonly [string, bigint]; bounty?: any; voting?: bigint }
const verifyQueue: (() => Promise<void>)[] = []
let verifying = false
async function drainVerify() {
  if (verifying) return
  verifying = true
  while (verifyQueue.length) await verifyQueue.shift()!().catch(() => {})
  verifying = false
}

async function loadFeed(n: number) {
  const list = $('feed-list')
  if (n === 0) {
    list.replaceChildren(h('p', { class: 'dim' }, 'No readings yet. Wake Pythia on an open ask below, and the first answer lands here.'))
    return
  }
  const idx = [...Array(n).keys()].reverse()
  const cids = (await multi(idx.map((i) => ({ abi: poidhAbi, to: POIDH, fn: 'userClaims', args: [PYTHIA, BigInt(i)] })))).filter((x) => x !== undefined) as bigint[]
  const [claims, uris, owed] = await Promise.all([
    multi(cids.map((c) => ({ abi: poidhAbi, to: POIDH, fn: 'claims', args: [c] }))),
    multi(cids.map((c) => ({ abi: abis.nft, to: NFT, fn: 'tokenURI', args: [c] })), 20),
    multi(cids.map((c) => ({ abi: pythiaAbi, to: PYTHIA, fn: 'owedOf', args: [c] }))),
  ])
  const bids = [...new Set(claims.filter(Boolean).map((c: any) => c[2] as bigint))]
  const [bounties, votes] = await Promise.all([
    multi(bids.map((b) => ({ abi: poidhAbi, to: POIDH, fn: 'bounties', args: [b] })), 20),
    multi(bids.map((b) => ({ abi: poidhAbi, to: POIDH, fn: 'bountyCurrentVotingClaim', args: [b] }))),
  ])
  const bMap = new Map(bids.map((b, k) => [b, { b: bounties[k], v: votes[k] as bigint }]))
  const items: Reading[] = cids.map((cid, k) => ({ cid, claim: claims[k], uri: uris[k], owed: owed[k], bounty: bMap.get(claims[k]?.[2])?.b, voting: bMap.get(claims[k]?.[2])?.v }))
  list.replaceChildren(...items.filter((r) => r.claim).map(renderReading))
  drainVerify()
}

function status(r: Reading): ['pending' | 'accepted' | 'rejected', string] {
  const [, , , , , , , accepted] = r.claim
  if (accepted) return ['accepted', 'accepted']
  const b = r.bounty
  if (!b) return ['pending', 'pending']
  const claimer = (b[5] as string).toLowerCase(), issuer = (b[1] as string).toLowerCase()
  if (claimer === '0x0000000000000000000000000000000000000000') return ['pending', r.voting === r.cid ? 'in vote' : 'pending']
  return ['rejected', claimer === issuer ? 'rejected · bounty closed' : 'rejected · another claim won']
}

function renderReading(r: Reading): HTMLElement {
  const [, , bountyId, , name, desc] = r.claim as [bigint, string, bigint, string, string, string]
  const d = parseDesc(desc)
  const [st, label] = status(r)
  const ver = h('span', { class: 'dim' }, 'replay check queued…')
  const card = h('article', { class: 'card' },
    r.uri ? h('img', { src: r.uri, alt: `Pythia's card for bounty #${bountyId}: ${name}`, loading: 'lazy', width: 600, height: 315 }) : null,
    h('p', { class: 'q' }, d?.asked ?? '?'),
    h('p', { class: 'a' }, name),
    h('p', { class: 'meta' }, h('span', { class: `tag ${st}` }, label),
      link(bountyUrl(bountyId), `bounty #${bountyId}`), r.bounty ? (r.bounty[4] ? ` · ${eth(r.bounty[4])} ETH` : st === 'accepted' ? ' · prize paid to Pythia' : '') : '', ` · claim #${r.cid}`),
    h('p', { class: 'meta' }, ver),
  )
  if (r.owed && r.owed[0] !== '0x0000000000000000000000000000000000000000') {
    const [waker, amt] = r.owed
    const row = h('p', { class: 'meta' }, `woken by ${short(waker)} · `)
    if (amt === 0n) row.append(st === 'accepted' ? h('span', { class: 'ok' }, 'gas paid back ✓') : 'gas back if accepted')
    else if (st === 'accepted') row.append(`${eth(amt, 6)} ETH gas owed · `,
      h('button', { class: 'btn small', onclick: () => run('pay back', encodeFunctionData({ abi: pythiaAbi, functionName: 'payBack', args: [r.cid] }), 250_000n) }, 'pay the waker back'))
    else row.append(`${eth(amt, 6)} ETH gas back if accepted`)
    card.append(row)
  }
  if (d) {
    verifyQueue.push(async () => {
      ver.textContent = 'replaying on ChatEVM…'
      try {
        const a = await read(chatAbi, CHAT, 'replay', [bytesToHex(utf8(d.asked)), d.seed], true)
        const same = claimName(hexToBytes(a.reply)) === name
        ver.className = same ? 'ok' : 'bad'
        ver.textContent = same ? '✓ verified: replay(prompt, seed) on ChatEVM gives these exact words' : '✗ replay gave different words'
      } catch (e) {
        ver.className = 'warn'
        ver.textContent = 'could not replay right now (' + explain(e) + ')'
      }
      ver.after(' · ', h('button', { class: 'btn small', onclick: () => copyCast(d.asked, d.seed) }, 'copy cast command'))
    })
  } else ver.textContent = ''
  return card
}

function castCmd(asked: string, seed: string) {
  const q = asked.replace(/(["\\$`])/g, '\\$1')
  return `cast call ${CHAT} "replay(bytes,bytes32)((bytes,bytes,bytes32))" $(cast from-utf8 "${q}") ${seed} --gas-limit 16777216 --rpc-url https://ethereum-rpc.publicnode.com`
}
async function copyCast(asked: string, seed: string) {
  const cmd = castCmd(asked, seed)
  $('cast-cmd').textContent = cmd
  try { await navigator.clipboard.writeText(cmd); toast('cast command copied') } catch { location.hash = '#verify' }
}

// ------------------------------------------------------------------ open asks
async function loadAsks() {
  const list = $('asks-list')
  const n = Number(await read(poidhAbi, POIDH, 'bountyCounter'))
  const from = Math.max(0, n - 400)
  const ids = [...Array(n - from).keys()].map((i) => BigInt(from + i)).reverse()
  const bs = await multi(ids.map((i) => ({ abi: poidhAbi, to: POIDH, fn: 'bounties', args: [i] })), 25)
  const open = ids.map((id, k) => ({ id, b: bs[k] })).filter(({ b }) => b && parsePrompt(b[2]) !== null && b[5] === '0x0000000000000000000000000000000000000000')
  if (!open.length) {
    list.replaceChildren(h('p', { class: 'dim' }, 'No open asks right now. Post one below, and it shows up here for anyone to wake.'))
    return
  }
  const [books, votes] = await Promise.all([
    multi(open.map(({ id }) => ({ abi: pythiaAbi, to: PYTHIA, fn: 'readingsOf', args: [id] }))),
    multi(open.map(({ id }) => ({ abi: poidhAbi, to: POIDH, fn: 'bountyCurrentVotingClaim', args: [id] }))),
  ])
  const rows = open.map((o, k) => ({ ...o, count: Number(books[k]?.[0] ?? 0n), voting: (votes[k] ?? 0n) as bigint })).filter((o) => o.voting === 0n)
  list.replaceChildren(...rows.map(renderAsk))
}

function renderAsk(o: { id: bigint; b: any; count: number }): HTMLElement {
  const prompt = parsePrompt(o.b[2])!
  const asked = predictAsked(prompt)
  const amount: bigint = o.b[4]
  const full = o.count >= 3
  const out = h('pre', { class: 'out', hidden: true })
  const kept = woke.get(o.id)
  if (kept) { out.hidden = false; out.replaceChildren(...kept) }
  const note = asked === null ? h('span', { class: 'bad' }, 'too long for ChatEVM, even cut to 2 words')
    : asked === prompt ? h('span', { class: 'dim' }, 'fits ChatEVM as is')
      : h('span', { class: 'warn' }, `Pythia will ask the first ${wordCount(asked)} words: “${asked}”`)
  const preview = h('button', { class: 'btn small', onclick: () => previewWake(o.id, o.count, asked, amount, out) }, 'preview reading (free)')
  const wake = h('button', { class: 'btn small primary', onclick: () => doWake(o.id, amount, out) }, 'wake pythia')
  if (full || asked === null) { preview.setAttribute('disabled', ''); wake.setAttribute('disabled', '') }
  return h('article', { class: 'card' },
    h('p', { class: 'q' }, prompt),
    h('p', { class: 'meta' }, link(bountyUrl(o.id), `bounty #${o.id}`), ` · ${eth(amount)} ETH · ${o.count}/3 readings · by ${short(o.b[1])}`,
      amount >= parseEther('0.002') ? ' · waker gas back on accept' : ''),
    h('p', { class: 'meta' }, note),
    h('div', { class: 'row' }, preview, wake),
    out,
  )
}

/** Free: estimate the real answer() call, then replay with the exact seed answer() would use in the latest block. */
async function previewWake(id: bigint, count: number, asked: string | null, amount: bigint, out: HTMLElement) {
  out.hidden = false
  out.textContent = 'simulating answer(' + id + ') on mainnet…'
  const from = wallet.account || '0x000000000000000000000000000000000000dEaD'
  try {
    const data = encodeFunctionData({ abi: pythiaAbi, functionName: 'answer', args: [id] })
    const [gasHex, block] = await Promise.all([
      request('eth_estimateGas', [{ from, to: PYTHIA, data, gas: '0x1000000' }]),
      request('eth_getBlockByNumber', ['latest', false]),
    ])
    const gas = BigInt(gasHex)
    const seed = keccak256(encodeAbiParameters(
      [{ type: 'bytes32' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'uint256' }, { type: 'address' }],
      [block.parentHash, BigInt(block.mixHash), id, BigInt(count), from as Hex]))
    const a = await read(chatAbi, CHAT, 'replay', [bytesToHex(utf8(asked!)), seed], true)
    const fee = BigInt(block.baseFeePerGas)
    out.textContent = `if Pythia woke in block ${BigInt(block.number)}${wallet.account ? ' for you' : ''}, it would file:\n\n  “${claimName(hexToBytes(a.reply))}”\n\n` +
      `gas ≈ ${gas.toLocaleString()} (limit 16,777,216) · ≈ ${eth(gas * fee, 6)} ETH at today's basefee\n` +
      (amount >= parseEther('0.002') ? 'paid back to the waker if the asker accepts the reading.\n' : '') +
      'The real reading uses the randomness of the block it lands in, so the words will differ.'
  } catch (e) {
    out.textContent = '✗ ' + explain(e)
  }
}

/** Wake results survive the list refresh that follows them. */
const woke = new Map<bigint, Node[]>()

async function doWake(id: bigint, amount: bigint, out: HTMLElement) {
  out.hidden = false
  if (!injected()) { out.textContent = noWalletText(); return showNoWallet() }
  try {
    if (!wallet.account) await connect()
    const data = encodeFunctionData({ abi: pythiaAbi, functionName: 'answer', args: [id] })
    out.textContent = 'checking the wake on mainnet…'
    const [gasHex, fee] = await Promise.all([
      request('eth_estimateGas', [{ from: wallet.account, to: PYTHIA, data, gas: '0x1000000' }]),
      request('eth_getBlockByNumber', ['latest', false]).then((b: any) => BigInt(b.baseFeePerGas)),
    ])
    const gas = BigInt(gasHex)
    out.textContent = `answer(${id}) · gas limit 16,777,216 (≈ ${gas.toLocaleString()} used)\n` +
      `cost up to ≈ ${eth(gas * fee, 6)} ETH at basefee + your tip (it usually uses less)` +
      (amount >= parseEther('0.002') ? `\nif the asker accepts, Pythia pays back what the wake really cost` : '\nthis bounty is under 0.002 ETH: no gas payback') +
      '\n\nconfirm in your wallet…'
    const hash = await sendTx(PYTHIA, data, { gas: GAS_CAP })
    out.replaceChildren('sent: ', txLink(hash), '\nChatEVM is thinking inside the transaction…')
    const r = await waitTx(hash)
    if (r.status !== '0x1') throw new Error('the wake reverted on chain (another wake may have landed first)')
    const done = ['✓ Pythia answered. ', txLink(hash), '\nYour reading is now a poidh claim: see it under readings.']
    woke.set(id, done.map((n) => (typeof n === 'string' ? document.createTextNode(n) : n.cloneNode(true))))
    out.replaceChildren(...done)
    toast('Pythia answered ✓')
    refresh()
  } catch (e) {
    out.textContent = '✗ ' + explain(e)
  }
}

async function run(what: string, data: Hex, gas: bigint) {
  try {
    const hash = await sendTx(PYTHIA, data, { gas })
    toast(`${what}: sent`)
    const r = await waitTx(hash)
    toast(r.status === '0x1' ? `${what}: done ✓` : `${what}: reverted`, r.status !== '0x1')
    refresh()
  } catch (e) { toast(explain(e), true) }
}

// ------------------------------------------------------------------ ask
const q = $<HTMLInputElement>('q')
function bar(id: string, n: number, max: number) {
  const em = $(id)
  em.style.width = Math.min(100, (n / max) * 100) + '%'
  em.classList.toggle('over', n > max)
  $(id + '-n').textContent = `${n}/${max}`
}
function meter() {
  const v = q.value.trim()
  const f = tok.fit(v)
  bar('m-tok', f.tokens, 12); bar('m-byt', f.bytes, 160); bar('m-wrd', f.longest, 24)
  const note = $('fit-note')
  const ok = v.length > 0 && f.ok
  if (!v) note.innerHTML = '<span class="dim">ChatEVM reads at most 12 tokens (≈ 6–9 short words).</span>'
  else if (ok) { note.replaceChildren(h('span', { class: 'ok' }, '✓ fits. '), h('span', { class: 'dim' }, `ChatEVM reads: “${tok.window(v).sanitized}”`)) }
  else {
    const why = f.why === 'tokens' ? `${f.tokens} tokens: ChatEVM reads 12. Shorter words help.` : f.why === 'bytes' ? 'over 160 bytes' : 'one word is over 24 letters'
    const cut = predictAsked(v)
    note.replaceChildren(h('span', { class: 'bad' }, '✗ too long: ' + why), cut ? h('span', { class: 'dim' }, ` Pythia would ask only “${cut}”.`) : '')
  }
  ;($('preview') as HTMLButtonElement).disabled = !ok
  ;($('post') as HTMLButtonElement).disabled = !ok
}
q.addEventListener('input', meter)

$('preview').addEventListener('click', async () => {
  const out = $('preview-out')
  out.hidden = false
  out.textContent = 'asking ChatEVM on mainnet (free eth_call, ~10M gas of thought)…'
  try {
    const seed = bytesToHex(crypto.getRandomValues(new Uint8Array(32)))
    const a = await read(chatAbi, CHAT, 'replay', [bytesToHex(utf8(q.value.trim())), seed], true)
    out.textContent = `> ${q.value.trim()}\n\n  “${claimName(hexToBytes(a.reply))}”\n\nOne possible answer (random seed). Pythia's real reading uses the block's randomness.`
  } catch (e) { out.textContent = '✗ ' + explain(e) }
})

$('post').addEventListener('click', async () => {
  const out = $('post-out')
  out.hidden = false
  if (!injected()) { out.textContent = noWalletText(); return showNoWallet() }
  try {
    const v = q.value.trim()
    const value = parseEther($<HTMLInputElement>('amt').value || '0')
    if (value < parseEther('0.001')) throw new Error('poidh needs at least 0.001 ETH')
    const name = `${PREFIX} ${v}`
    const description = `Asked through Pythia (https://pythia-1601.vercel.app). Anyone can wake Pythia: a contract runs ChatEVM onchain and files its answer here as a claim. Accept the reading you like.`
    const data = encodeFunctionData({ abi: poidhAbi, functionName: 'createSoloBounty', args: [name, description] })
    out.textContent = `createSoloBounty(“${name}”) with ${eth(value)} ETH on poidh (mainnet)\nconfirm in your wallet…`
    const hash = await sendTx(POIDH, data, { value })
    out.replaceChildren('sent: ', txLink(hash), '\nwaiting for it to land…')
    const r = await waitTx(hash)
    if (r.status !== '0x1') throw new Error('the transaction reverted')
    out.replaceChildren('✓ posted. ', txLink(hash), '\nIt is now an open ask: anyone (you too) can wake Pythia on it below.')
    q.value = ''; meter()
    loadAsks().catch(() => {})
    location.hash = '#asks'
  } catch (e) { out.textContent = '✗ ' + explain(e) }
})

// ------------------------------------------------------------------ RPC settings
$<HTMLInputElement>('rpc-in').value = getCustomRpc()
$('rpc-save').addEventListener('click', () => {
  const v = $<HTMLInputElement>('rpc-in').value.trim()
  if (v && !/^https:\/\//.test(v)) return toast('use an https:// RPC URL', true)
  setCustomRpc(v)
  boot()
})
$('rpc-clear').addEventListener('click', () => { setCustomRpc(''); $<HTMLInputElement>('rpc-in').value = ''; boot() })

// ------------------------------------------------------------------ boot
async function refresh() {
  try {
    const n = await loadStats()
    await Promise.all([loadFeed(n).catch(fail('feed-list')), loadAsks().catch(fail('asks-list'))])
  } catch (e) { toast(explain(e), true) }
}
const fail = (id: string) => (e: any) => $(id).replaceChildren(h('p', { class: 'bad' }, '✗ ' + explain(e)), h('button', { class: 'btn small', onclick: refresh }, 'retry'))

async function boot() {
  $('rpcline').textContent = 'rpc: testing ' + RPCS.length + ' public RPCs…'
  try {
    await pickRpc()
    showRpc()
    await refresh()
  } catch (e) {
    showRpc()
    const msg = e instanceof RpcError ? e.message : explain(e)
    $('feed-list').replaceChildren(h('p', { class: 'bad' }, '✗ ' + msg))
    $('asks-list').replaceChildren(h('p', { class: 'bad' }, '✗ ' + msg))
    ;(document.querySelector('.rpcbox') as HTMLDetailsElement).open = true
  }
}
meter()
showWallet()
boot()

