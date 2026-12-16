// End-to-end check of the site against a local anvil fork of mainnet (real Pythia, ChatEVM and poidh state).
// A stub EIP-1193 wallet forwards to anvil (auto-impersonate), so posting, waking and paying back are real txs on the fork.
// Usage: anvil --fork-url $ETH_RPC_URL --auto-impersonate --port 8545 &  npx vite preview --port 4173 &  node e2e/fork.mjs
import { createRequire } from 'node:module'
const { chromium, devices } = createRequire(import.meta.url)('playwright') // the preinstalled Playwright (NODE_PATH)
import { execFileSync } from 'node:child_process'

const ANVIL = 'http://127.0.0.1:8545', SITE = 'http://127.0.0.1:4173/'
const ME = '0x' + execFileSync('cast', ['keccak', 'pythia-e2e-user']).toString().trim().slice(26)
const cast = (...a) => execFileSync('cast', [...a, '--rpc-url', ANVIL]).toString().trim()
cast('rpc', 'anvil_setBalance', ME, '0x8ac7230489e80000')
const out = process.argv[2] || 'e2e-shots'

const proxy = process.env.HTTPS_PROXY ? { server: process.env.HTTPS_PROXY, bypass: '127.0.0.1,localhost' } : undefined
const browser = await chromium.launch({ proxy })
const ctx = await browser.newContext({ ...devices['iPhone 13'] })
await ctx.addInitScript(([anvil, me]) => {
  localStorage.setItem('pythia.rpc', anvil)
  let id = 0
  window.ethereum = {
    async request({ method, params = [] }) {
      if (method === 'eth_requestAccounts' || method === 'eth_accounts') return [me]
      if (method === 'eth_chainId') return '0x1'
      if (method === 'wallet_switchEthereumChain') return null
      const r = await fetch(anvil, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ jsonrpc: '2.0', id: ++id, method, params }) }).then((r) => r.json())
      if (r.error) throw Object.assign(new Error(r.error.message), { code: r.error.code, data: r.error.data })
      return r.result
    },
    on() {},
  }
}, [ANVIL, ME])
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
page.on('console', (m) => m.type() === 'error' && errors.push(m.text()))
const t0 = Date.now()
const step = (s) => console.log('·', `[${Math.round((Date.now() - t0) / 1000)}s]`, s)
const shot = (n) => page.screenshot({ path: `${out}/${n}.png`, fullPage: false })

await page.goto(SITE)
await page.waitForFunction(() => document.getElementById('rpcline').textContent.includes('✓'), null, { timeout: 60000 })
step('rpc: ' + await page.textContent('#rpcline'))
await page.waitForFunction(() => document.getElementById('s-readings').textContent !== '–', null, { timeout: 60000 })
await shot('1-hero')

// ask: the fit meter, a too-long question, then a fitting one
await page.fill('#q', 'why do we keep the lights on when nobody is home')
step('long q: ' + await page.textContent('#fit-note'))
await page.fill('#q', 'what should i build next')
step('fit q: ' + await page.textContent('#fit-note'))
await page.click('#preview')
await page.waitForFunction(() => document.getElementById('preview-out').textContent.includes('“'), null, { timeout: 480000 })
step('preview: ' + (await page.textContent('#preview-out')).split('\n')[2])
await page.locator('#ask').scrollIntoViewIfNeeded(); await shot('2-ask')

await page.click('#post')
try { await page.waitForFunction(() => /✓ posted|✗/.test(document.getElementById('post-out').textContent), null, { timeout: 480000 }) }
catch (e) { console.log('post-out was:', await page.textContent('#post-out'), '| errors:', errors.join(' || ')); throw e }
step('post: ' + (await page.textContent('#post-out')).split('\n')[0])

// the new ask shows up: preview it, then wake Pythia on it
const ask = page.locator('#asks-list article', { hasText: 'what should i build next' }).first()
try { await ask.waitFor({ timeout: 480000 }) } catch (e) { console.log('· asks-list was:', (await page.textContent('#asks-list')).slice(0, 300)); throw e }
await ask.getByText('preview reading (free)').click()
await ask.locator('pre').filter({ hasText: /would file|✗/ }).waitFor({ timeout: 480000 })
step('preview wake: ' + (await ask.locator('pre').textContent()).replace(/\n+/g, ' | ').slice(0, 200))
await ask.getByText('wake pythia').click()
try { await ask.locator('pre').filter({ hasText: /Pythia answered|✗/ }).waitFor({ timeout: 480000 }) }
catch (e) { console.log('· wake pre was:', await ask.locator('pre').textContent()); throw e }
step('wake: ' + (await ask.locator('pre').textContent()).split('\n')[0])

// the reading is in the feed and verifies by replay
const reading = page.locator('#feed-list article').first()
await reading.waitFor({ timeout: 60000 })
await reading.locator('span', { hasText: /verified|different|could not/ }).waitFor({ timeout: 480000 })
step('feed: ' + (await reading.textContent()).replace(/\s+/g, ' ').slice(0, 260))
await page.locator('#feed').scrollIntoViewIfNeeded(); await shot('3-feed')

// the asker accepts on poidh (outside this site); then anyone pays the waker back from the page
const bid = BigInt(cast('call', '0xE731dFadBFf20542E10D09D26Fc71445C70d4232', 'bountyCounter()(uint256)').split(' ')[0]) - 1n
const cid = cast('call', '0xE731dFadBFf20542E10D09D26Fc71445C70d4232', 'claimCounter()(uint256)').split(' ')[0]
cast('send', '0xE731dFadBFf20542E10D09D26Fc71445C70d4232', 'acceptClaim(uint256,uint256)', String(bid), String(BigInt(cid) - 1n), '--from', ME, '--unlocked')
await page.reload()
const acc = page.locator('#feed-list article').first()
await acc.getByText('pay the waker back').waitFor({ timeout: 480000 })
step('accepted: ' + (await acc.locator('.tag').textContent()))
await acc.getByText('pay the waker back').click()
await page.waitForFunction(() => /gas paid back ✓/.test(document.getElementById('feed-list').textContent), null, { timeout: 480000 })
step('paid back')
const stats = await page.evaluate(() => ['s-readings', 's-earned', 's-treasury', 's-refunded'].map((i) => i.slice(2) + '=' + document.getElementById(i).textContent).join(' '))
step('stats: ' + stats)
await page.locator('#feed').scrollIntoViewIfNeeded(); await shot('4-accepted')
await page.locator('#verify').scrollIntoViewIfNeeded(); await shot('5-verify')
step('page errors: ' + (errors.length ? errors.join(' || ') : 'none'))
await browser.close()
