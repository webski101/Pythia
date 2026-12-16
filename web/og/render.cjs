// Renders og/og.html to public/og.png at exactly 1200x630.
const { chromium } = require('playwright')
const path = require('path')
;(async () => {
  const b = await chromium.launch()
  const p = await b.newPage({ viewport: { width: 1200, height: 630 }, deviceScaleFactor: 1 })
  await p.goto('file://' + path.join(__dirname, 'og.html'))
  await p.screenshot({ path: path.join(__dirname, '..', 'public', 'og.png') })
  await b.close()
})()
