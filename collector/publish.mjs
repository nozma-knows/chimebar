import { WebSocket } from 'ws'
import { setTimeout as sleep } from 'node:timers/promises'
import { api, seal } from './account.mjs'

export function report({ available, rows, t3Status }) {
  console.log(
    'Available sources: ' +
      (available.join(', ') || 'none') +
      ' · ' +
      rows.length +
      ' recent or active sessions',
  )
  if (t3Status) console.log('T3 Code: ' + t3Status)
}
export async function start(cfg, read, base, onConnection = () => {}) {
  const { endpoint } = api(cfg, base)
  const controller = new AbortController()
  let socket,
    revocation = false,
    delay = 1000,
    latest = [],
    last = '',
    sent = 0,
    sources
  const stop = () => {
    controller.abort()
    socket?.terminate()
  }
  for (const sig of ['SIGINT', 'SIGTERM']) process.once(sig, stop)
  function send() {
    if (socket?.readyState !== WebSocket.OPEN || socket.bufferedAmount > 131072) return
    let count = latest.length
    while (true) {
      try {
        socket.send(seal(cfg, latest.slice(0, count)))
        sent = Date.now()
        break
      } catch (e) {
        if (e.message !== 'Snapshot too large' || count === 0) throw e
        count = Math.floor(count * 0.8)
      }
    }
  }
  try {
    while (!controller.signal.aborted) {
      const initial = await read()
      if (controller.signal.aborted) break
      latest = initial.rows
      console.log('Connecting to AgentPulse…')
      socket = new WebSocket(endpoint, {
        headers: { Authorization: 'Bearer ' + cfg.token },
        handshakeTimeout: 12000,
        followRedirects: false,
        perMessageDeflate: false,
        maxPayload: 131072,
      })
      const disconnected = new AbortController()
      const currentSocket = socket
      currentSocket.on('error', () => currentSocket.terminate())
      socket.on('unexpected-response', (_, res) => {
        if ([401, 403].includes(res.statusCode)) revocation = true
        res.destroy()
        currentSocket.terminate()
      })
      socket.on('close', (code) => {
        if (code === 4001) revocation = true
        onConnection(false)
        disconnected.abort()
      })
      let alive = true
      const heartbeat = setInterval(() => {
        if (currentSocket.readyState !== WebSocket.OPEN) return
        if (!alive) return currentSocket.terminate()
        alive = false
        currentSocket.ping()
      }, 45000)
      currentSocket.on('pong', () => {
        alive = true
      })
      currentSocket.on('close', () => clearInterval(heartbeat))
      currentSocket.on('open', () => {
        onConnection(true)
        console.log('Connected. Press Ctrl+C to stop.')
        delay = 1000
        sent = 0
        send()
      })
      socket.on('message', (data, binary) => {
        if (!binary && data.toString() === 'refresh' && sent) send()
      })
      const signal = AbortSignal.any([controller.signal, disconnected.signal])
      let first = true
      while (!signal.aborted) {
        const result = first ? initial : await read()
        first = false
        if (signal.aborted) break
        latest = result.rows
        const current = JSON.stringify(
          latest.map((r) => ({
            ...r,
            updated: ['Failed', 'Stopped', 'Completed'].includes(r.phase) ? r.updated : 0,
          })),
        )
        const summary = JSON.stringify([result.available, result.t3Status, latest.length])
        if (sources !== summary) {
          report(result)
          sources = summary
        }
        if (current !== last || Date.now() - sent > 55000) send()
        last = current
        await sleep(latest.length ? 6000 : 12000, null, { signal }).catch(() => {})
      }
      if (revocation)
        throw Error(
          'Device not authorized. Check Account & Devices on your Mac, then log out and pair again.',
        )
      if (!controller.signal.aborted) await sleep(delay, null, { signal: controller.signal }).catch(() => {})
      delay = Math.min(60000, delay * 2)
    }
  } finally {
    for (const sig of ['SIGINT', 'SIGTERM']) process.off(sig, stop)
    socket?.terminate()
  }
}
