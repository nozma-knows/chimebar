import { spawn } from 'node:child_process'
import { createConnection, createServer } from 'node:net'
import { lstatSync, unlinkSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'

// The control socket lives alongside the user-only pairing file. No TCP port,
// PID-based kills, shell startup changes or credentials in command arguments.
export async function request(path, action = 'status') {
  return new Promise((resolve, reject) => {
    const socket = createConnection(path)
    socket.setTimeout(3000, () => socket.destroy(Error('Collector status timed out.')))
    socket.on('connect', () => socket.write(action + '\n'))
    let reply = ''
    socket.setEncoding('utf8').on('data', (data) => { reply += data })
    socket.on('end', () => reply ? resolve(reply.trim()) : reject(Error('No response from collector.')))
    socket.on('error', (error) => {
      if (['ENOENT', 'ECONNREFUSED'].includes(error.code)) resolve(null)
      else reject(error)
    })
  })
}

export async function control(path, status, stop) {
  if (Buffer.byteLength(path) > 107) throw Error('Home path too long for the Linux collector socket.')
  // Only remove an orphan socket. A second start must never replace a live listener.
  let previous
  try { previous = lstatSync(path) } catch (e) { if (e.code !== 'ENOENT') throw e }
  if (previous) {
    if (!previous.isSocket()) throw Error('Unexpected file at collector socket path.')
    if (await request(path)) throw Error('Collector already running. Use status or stop.')
    try {
      if (lstatSync(path).ino === previous.ino) unlinkSync(path)
    } catch (e) { if (e.code !== 'ENOENT') throw e }
  }
  const server = createServer((socket) => {
    socket.setTimeout(2000, () => socket.destroy())
    socket.on('error', () => socket.destroy())
    let input = ''
    socket.on('data', (chunk) => {
      input += chunk.toString()
      if (input.length > 8) return socket.destroy()
      if (input === 'status\n') socket.end(status() + '\n')
      if (input === 'stop\n') {
        socket.end('Stopping collector.\n')
        stop()
      }
    })
  })
  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(path, resolve)
  })
  return server
}

export async function background(path, script) {
  const running = await request(path)
  if (running?.startsWith('AgentPulse foreground'))
    throw Error('A foreground collector is running. Stop it with Ctrl+C before starting background mode.')
  if (running) return running
  // A new session and no inherited stdio allow the SSH launcher to exit.
  const child = spawn(process.execPath, [script, 'start'], {
    detached: true,
    stdio: 'ignore',
    env: { ...process.env, AGENTPULSE_DETACHED: '1' },
  })
  child.unref()
  let failure
  child.once('error', (e) => { failure = e })
  for (let i = 0; i < 50; i++) {
    await sleep(100)
    const result = await request(path)
    if (result) return result
    if (failure || child.exitCode !== null || child.signalCode) break
  }
  throw Error('Background startup failed. Run node agentpulse.mjs start to see the error.')
}

export async function stopBackground(path) {
  if (!await request(path, 'stop')) return 'Collector is already stopped.'
  for (let i = 0; i < 120; i++) {
    await sleep(100)
    if (!await request(path)) return 'Collector stopped. Pairing retained.'
  }
  throw Error('Collector is still stopping. Check status again.')
}
