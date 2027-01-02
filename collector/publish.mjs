import { watch } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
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
// Watch directories so SQLite checkpointing and atomic file replacement
// don't detach the listener. Retain changes while the source CLI is busy.
export function sessionEvents(home = homedir(), root = process.env.T3CODE_HOME || join(home, '.t3'),
                              codex = process.env.CODEX_HOME || join(home, '.codex')) {
  const providers = [
    ['hooks', join(home, '.local/share/chimebar/events'), /\.json$/],
    ['t3', join(root, 'userdata'), /^(statev2\.sqlite(-wal)?|server-runtime\.json)$/],
    ['codex', codex, /^(state_5|thread_history_1)\.sqlite(-wal)?$/],
    ['claude', join(home, '.claude', 'sessions'), /\.json$/],
  ]
  // Directory events can miss in-place writes (notably on macOS).
  // Watch both the files and their parents to survive log rotation.
  for (const [source, dir, names] of [
    ['t3', join(root, 'userdata'), ['statev2.sqlite']],
    ['codex', codex, ['state_5.sqlite', 'thread_history_1.sqlite']],
  ]) {
    for (const name of names) {
      providers.push([source, join(dir, name)], [source, join(dir, name + '-wal')])
    }
  }
  const watchers = new Map(), dirty = new Set()
  let wake, ready = 0, last = -Infinity
  function reconnect() {
    for (const [source, path, files] of providers) {
      if (watchers.has(path)) continue
      try {
        const handle = watch(path, { persistent: false }, (event, name) => {
          if (files && name && !files.test(name)) return
          if (!files && event === 'rename') handle.close()
          if (!dirty.size) ready = Math.max(performance.now() + 65, last + 350)
          dirty.add(source)
          wake?.()
        })
        watchers.set(path, handle)
        handle.on('error', () => handle.close())
        handle.on('close', () => watchers.delete(path))
      } catch { /* Source missing or filesystem lacks watch support. Keep polling. */ }
    }
  }
  reconnect()
  return {
    async next(deadline, signal) {
      while (!signal.aborted) {
        const now = performance.now()
        if (now >= deadline) {
          dirty.clear()
          reconnect()
          return // full fallback scan
        }
        if (dirty.size && now >= ready) {
          last = now
          reconnect()
          const batch = new Set(dirty)
          dirty.clear()
          return batch
        }
        const until = dirty.size ? Math.min(ready, deadline) : deadline
        await new Promise((resolve) => {
          const finish = () => {
            clearTimeout(timer)
            signal.removeEventListener('abort', finish)
            wake = undefined
            resolve()
          }
          const timer = setTimeout(finish, Math.ceil(until - now))
          signal.addEventListener('abort', finish, { once: true })
          if (!dirty.size) wake = finish
        })
      }
    },
    close() { for (const handle of watchers.values()) handle.close() },
  }
}

export async function start(cfg, read, base, onConnection = () => {}, watchSources = sessionEvents) {
  const { endpoint } = api(cfg, base)
  const controller = new AbortController()
  const events = watchSources()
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
      console.log('Connecting to Chimebar…')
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
      // Commit the provisional frame to the same deduplication state as a
      // verified frame so a quick completion or correction is always sent.
      function publish(rows) {
        if (signal.aborted) return
        latest = rows
        const current = JSON.stringify(
          latest.map((r) => ({
            ...r,
            updated: ['Failed', 'Stopped', 'Completed'].includes(r.phase) ? r.updated : 0,
          })),
        )
        if (current !== last || Date.now() - sent > 55000) send()
        last = current
      }
      let first = true, changed, deadline
      while (!signal.aborted) {
        const result = first ? initial : await read(changed, publish)
        first = false
        if (signal.aborted) break
        publish(result.rows)
        const summary = JSON.stringify([result.available, result.t3Status, latest.length])
        if (sources !== summary) {
          report(result)
          sources = summary
        }
        if (!changed) deadline = performance.now() + (latest.length ? 6000 : 12000)
        changed = await events.next(deadline, signal)
      }
      if (revocation)
        throw Error(
          'Device not authorized. Check Account & Devices on your Mac, then log out and pair again.',
        )
      if (!controller.signal.aborted) await sleep(delay, null, { signal: controller.signal }).catch(() => {})
      delay = Math.min(60000, delay * 2)
    }
  } finally {
    events.close()
    for (const sig of ['SIGINT', 'SIGTERM']) process.off(sig, stop)
    socket?.terminate()
  }
}
