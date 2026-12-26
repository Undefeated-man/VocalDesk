import { spawn } from 'node:child_process'
import { createServer } from 'vite'
import electron from 'electron'

const server = await createServer()
await server.listen()
const child = spawn(electron, ['.', '--dev'], { stdio: 'inherit' })
child.on('exit', async code => {
  await server.close()
  process.exitCode = code ?? 1
})
