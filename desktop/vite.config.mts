import { randomBytes } from 'node:crypto'
import { defineConfig } from 'vitest/config'
import react from '@vitejs/plugin-react'

export default defineConfig(({ command }) => {
  const nonce = randomBytes(18).toString('base64')
  return {
    base: './',
    html: command === 'serve' ? { cspNonce: nonce } : undefined,
    plugins: [react(), {
      name: 'dev-react-refresh-csp',
      apply: 'serve' as const,
      transformIndexHtml(html: string) {
        return html.replace("script-src 'self'", "script-src 'self' 'nonce-" + nonce + "'")
          .replace("connect-src 'self'", "connect-src 'self' ws://127.0.0.1:5173")
      }
    }],
    build: { target: 'es2022' },
    server: { host: '127.0.0.1', port: 5173, strictPort: true },
    test: { environment: 'node', include: ['src/__tests__/**/*.test.{ts,tsx}'] }
  }
})
