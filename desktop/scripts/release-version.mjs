import { readFileSync, writeFileSync } from 'node:fs'

const match = /^v(\d+\.\d+\.\d+)$/.exec(process.env.GITHUB_REF_NAME ?? '')
if (!match) throw new Error('Expected a vX.Y.Z release tag')
const manifest = new URL('../package.json', import.meta.url)
const pkg = JSON.parse(readFileSync(manifest, 'utf8'))
pkg.version = match[1]
writeFileSync(manifest, JSON.stringify(pkg, null, 2) + '\n')
