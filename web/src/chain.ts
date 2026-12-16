// Chain access for Pythia's page: public RPCs tested at load (they must allow 16,777,216-gas eth_calls, which ChatEVM
// needs), automatic fallback, an optional custom RPC kept in localStorage, Multicall3 batching, and an injected wallet.
import { decodeFunctionResult, encodeFunctionData, parseAbi, type Abi, type Hex } from 'viem'

export const PYTHIA = '0x6e702fB6932f7dbf089E51148671A07Bbe3b543d' as const
export const CHAT = '0x3165Ad535cFde975687fcB1999a7b6F8E9b1C6D0' as const
export const ORACLE = '0xC5Cb14579c360E560d68De0fd4A50F265813be07' as const
export const POIDH = '0xE731dFadBFf20542E10D09D26Fc71445C70d4232' as const
export const NFT = '0x9c5F45D5e1382e4058D334d93C6c01442012a4D9' as const
const MC3 = '0xcA11bde05977b3631167028862bE2a173976CA11' as const
export const DEPLOY_TX = '0xe04254e2bffba9cbabf38808b38665f4501b38d17c95aae807251a486b46e6ec'
export const GAS_CAP = 16_777_216n
const GAS_HEX = '0x1000000'

export const pythiaAbi = parseAbi([
  'function answer(uint256 bountyId) returns (uint256)',
  'function sweep() returns (uint256)',
  'function payBack(uint256 claimId) returns (uint256)',
  'function totals() view returns (uint64 readings, uint96 refunded, uint96 earned)',
  'function readingsOf(uint256 bountyId) view returns (uint256 count, uint256 lastBlock, uint256[] claimIds)',
  'function owedOf(uint256 claimId) view returns (address waker, uint256 amount)',
  'error NotAnAsk()', 'error ReadingsCapped()', 'error AlreadyReadThisBlock()', 'error PromptTooLong()',
  'error ModelFailed(bytes data)', 'error NothingToSweep()', 'error NothingOwed()', 'error NotAccepted()',
  'error EmptyTreasury()', 'error TransferFailed()', 'error Reentrancy()',
])
export const poidhAbi = parseAbi([
  'function bounties(uint256) view returns (uint256 id, address issuer, string name, string description, uint256 amount, address claimer, uint256 createdAt, uint256 claimId)',
  'function claims(uint256) view returns (uint256 id, address issuer, uint256 bountyId, address bountyIssuer, string name, string description, uint256 createdAt, bool accepted)',
  'function bountyCounter() view returns (uint256)',
  'function userClaims(address, uint256) view returns (uint256)',
  'function pendingWithdrawals(address) view returns (uint256)',
  'function bountyCurrentVotingClaim(uint256) view returns (uint256)',
  'function createSoloBounty(string name, string description) payable',
  'error BountyClosed()', 'error BountyClaimed()', 'error VotingOngoing()', 'error BountyNotFound()',
  'error MinimumBountyNotMet()', 'error NoEther()', 'error ContractsCannotCreateBounties()', 'error IssuerCannotClaim()',
])
export const chatAbi = parseAbi([
  'function replay(bytes prompt, bytes32 seed) view returns ((bytes read, bytes reply, bytes32 seed))',
  'function card() view returns (string)',
])
const nftAbi = parseAbi(['function tokenURI(uint256) view returns (string)'])
const mcAbi = parseAbi([
  'struct Call3 { address target; bool allowFailure; bytes callData; }',
  'struct Result { bool success; bytes returnData; }',
  'function aggregate3(Call3[] calls) payable returns (Result[] returnData)',
])
export const abis = { pythia: pythiaAbi, poidh: poidhAbi, chat: chatAbi, nft: nftAbi }

// ------------------------------------------------------------------ RPCs
export const RPCS = [
  'https://ethereum-rpc.publicnode.com',
  'https://eth.drpc.org',
  'https://rpc.mevblocker.io',
  'https://ethereum.publicnode.com',
  'https://eth.llamarpc.com',
  'https://1rpc.io/eth',
]
const KEY = 'pythia.rpc'
export function getCustomRpc(): string {
  try { return localStorage.getItem(KEY) || '' } catch { return '' }
}
export function setCustomRpc(url: string) {
  try { url ? localStorage.setItem(KEY, url) : localStorage.removeItem(KEY) } catch { /* private mode: keep it for this visit only */ }
}

export class RpcError extends Error {
  constructor(msg: string, public data?: Hex, public code?: number) { super(msg) }
}

let id = 0
async function rpcAt(url: string, method: string, params: unknown[], timeoutMs = 20_000): Promise<any> {
  const ctl = new AbortController()
  const t = setTimeout(() => ctl.abort(), timeoutMs)
  try {
    const res = await fetch(url, {
      method: 'POST', headers: { 'content-type': 'application/json' }, signal: ctl.signal,
      body: JSON.stringify({ jsonrpc: '2.0', id: ++id, method, params }),
    })
    if (!res.ok) throw new RpcError(`HTTP ${res.status}`)
    const j = await res.json()
    if (j.error) throw new RpcError(j.error.message || 'rpc error', j.error.data, j.error.code)
    return j.result
  } finally { clearTimeout(t) }
}

export type RpcState = { url: string | null; tried: { url: string; ok: boolean; why?: string }[] }
export const rpc: RpcState = { url: null, tried: [] }

/** Can this RPC serve ChatEVM? Mainnet, and an eth_call with a 16,777,216 gas limit goes through. */
async function probe(url: string, timeoutMs = 8000): Promise<string> {
  const chain = await rpcAt(url, 'eth_chainId', [], timeoutMs)
  if (chain !== '0x1') throw new RpcError('not Ethereum mainnet')
  const data = encodeFunctionData({ abi: chatAbi, functionName: 'card' })
  try {
    const out = await rpcAt(url, 'eth_call', [{ to: CHAT, data, gas: GAS_HEX }, 'latest'], timeoutMs)
    if (!out || out === '0x') throw new RpcError('empty reply')
  } catch (e: any) {
    if (/gas/i.test(e.message || '')) throw new RpcError('caps eth_call gas below 16,777,216')
    throw e
  }
  return url
}

/** Pick an RPC: the custom one first (if set and working), else the fastest public one that passes. */
export async function pickRpc(): Promise<string> {
  rpc.tried = []
  const custom = getCustomRpc()
  if (custom) {
    try { rpc.url = await probe(custom, 30_000); rpc.tried.push({ url: custom, ok: true }); return custom } // your own node: be patient
    catch (e: any) { rpc.tried.push({ url: custom, ok: false, why: e.message }) }
  }
  const results = RPCS.map((u) => probe(u).then(
    (ok) => { rpc.tried.push({ url: u, ok: true }); return ok },
    (e) => { rpc.tried.push({ url: u, ok: false, why: e?.message || 'unreachable' }); throw e },
  ))
  try {
    rpc.url = await Promise.any(results)
    return rpc.url
  } catch {
    rpc.url = null
    throw new RpcError('No RPC answered a 16,777,216-gas call. Add a custom mainnet RPC below.')
  }
}

export async function request(method: string, params: unknown[]): Promise<any> {
  if (!rpc.url) await pickRpc()
  try {
    return await rpcAt(rpc.url!, method, params)
  } catch (e) {
    if (e instanceof RpcError && e.code !== undefined) throw e // the node answered: a revert or a real error
    try { return await rpcAt(rpc.url!, method, params, 45_000) } catch (e2) { // one patient retry on the same RPC
      if (e2 instanceof RpcError && e2.code !== undefined) throw e2
    }
    const dead = rpc.url
    await pickRpc() // network failure: fall back to another RPC once
    if (rpc.url === dead) throw e
    return rpcAt(rpc.url!, method, params)
  }
}

// ------------------------------------------------------------------ reads
export async function ethCall(to: string, data: Hex, opts: { gas?: boolean; from?: string; block?: string } = {}): Promise<Hex> {
  const tx: Record<string, string> = { to, data }
  if (opts.gas) tx.gas = GAS_HEX
  if (opts.from) tx.from = opts.from
  return request('eth_call', [tx, opts.block || 'latest'])
}

export async function read<const A extends Abi>(abi: A, to: string, functionName: string, args: unknown[] = [], gas = false): Promise<any> {
  const data = encodeFunctionData({ abi, functionName, args } as any)
  const out = await ethCall(to, data, { gas })
  return decodeFunctionResult({ abi, functionName, data: out } as any)
}

export type Call = { abi: Abi; to: string; fn: string; args?: unknown[] }
/** Batch view calls through Multicall3. Failed calls come back as undefined. */
export async function multi(calls: Call[], chunk = 60): Promise<any[]> {
  const out: any[] = []
  for (let i = 0; i < calls.length; i += chunk) {
    const part = calls.slice(i, i + chunk)
    const data = encodeFunctionData({
      abi: mcAbi, functionName: 'aggregate3',
      args: [part.map((c) => ({ target: c.to as Hex, allowFailure: true, callData: encodeFunctionData({ abi: c.abi, functionName: c.fn, args: c.args || [] } as any) }))],
    })
    const res = decodeFunctionResult({ abi: mcAbi, functionName: 'aggregate3', data: await ethCall(MC3, data) }) as readonly { success: boolean; returnData: Hex }[]
    res.forEach((r, k) => {
      const c = part[k]
      try { out.push(r.success ? decodeFunctionResult({ abi: c.abi, functionName: c.fn, data: r.returnData } as any) : undefined) }
      catch { out.push(undefined) }
    })
  }
  return out
}

// ------------------------------------------------------------------ wallet (EIP-1193)
type Eip1193 = { request(a: { method: string; params?: unknown[] }): Promise<any>; on?(e: string, f: (...a: any[]) => void): void }
export const wallet = { provider: null as Eip1193 | null, account: null as string | null, chainId: null as string | null }

export function injected(): Eip1193 | null {
  return ((globalThis as any).ethereum as Eip1193) || null
}

export async function connect(): Promise<string> {
  const p = injected()
  if (!p) throw new Error('NO_WALLET')
  wallet.provider = p
  const [acct] = await p.request({ method: 'eth_requestAccounts' })
  wallet.account = acct
  await ensureMainnet()
  p.on?.('accountsChanged', (a: string[]) => { wallet.account = a[0] || null; dispatchEvent(new Event('wallet')) })
  p.on?.('chainChanged', (c: string) => { wallet.chainId = c; dispatchEvent(new Event('wallet')) })
  dispatchEvent(new Event('wallet'))
  return acct
}

export async function ensureMainnet() {
  const p = wallet.provider!
  wallet.chainId = await p.request({ method: 'eth_chainId' })
  if (wallet.chainId === '0x1') return
  try {
    await p.request({ method: 'wallet_switchEthereumChain', params: [{ chainId: '0x1' }] })
    wallet.chainId = '0x1'
  } catch {
    throw new Error('WRONG_NETWORK')
  }
}

export async function sendTx(to: string, data: Hex, opts: { value?: bigint; gas?: bigint } = {}): Promise<Hex> {
  if (!wallet.account) await connect()
  await ensureMainnet()
  const tx: Record<string, string> = { from: wallet.account!, to, data }
  if (opts.value) tx.value = '0x' + opts.value.toString(16)
  if (opts.gas) tx.gas = '0x' + opts.gas.toString(16)
  return wallet.provider!.request({ method: 'eth_sendTransaction', params: [tx] })
}

export async function waitTx(hash: string, onTick?: (n: number) => void): Promise<any> {
  for (let i = 0; i < 120; i++) {
    const r = await request('eth_getTransactionReceipt', [hash]).catch(() => null)
    if (r) return r
    onTick?.(i)
    await new Promise((ok) => setTimeout(ok, 3000))
  }
  throw new Error('still pending after 6 minutes: check the transaction on Etherscan')
}
