import { defineConfig } from 'vite'

// Relative asset paths: the same build runs from Vercel and from ABX FS (onchain hosting).
export default defineConfig({
  base: './',
  build: { target: 'es2022', assetsInlineLimit: 0, modulePreload: false, reportCompressedSize: true },
})
