#!/usr/bin/env node
import { mkdirSync, readFileSync, writeFileSync, existsSync, unlinkSync, statSync, chmodSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { homedir, hostname } from 'node:os'
import { join } from 'node:path'
import { background, control, request, stopBackground } from './background.mjs'
import { startup } from './autostart.mjs'
import { createInterface } from 'node:readline/promises'
import { start, report } from './publish.mjs'
import { api, origin, login, enroll, remove } from './account.mjs'

const dir = join(homedir(), '.agentpulse')
const file = join(dir, 'collector.json')
const socket = join(dir, 'collector.sock')
const linux = process.platform === 'linux'
const auto = startup(homedir())
// Keep the established launcher path for old controllers and startup hooks.
const launcher = fileURLToPath(import.meta.url)
const command = process.argv[2]
const name = (process.argv.slice(3).join(' ').trim() || hostname() || 'VM').slice(0, 48)
if (process.platform !== 'win32') process.umask(0o077)

// Keep the control socket compatible with AgentPulse managers and running collectors.
const displayStatus = text => text?.replace(/^AgentPulse /, 'Chimebar ')

function credentials() {
  if (!existsSync(file)) throw Error('Use node chimebar.mjs login first.')
  if (process.platform !== 'win32' && statSync(file).mode & 0o077)
    throw Error('Restrict collector.json to its owner first (chmod 600).')
  const cfg = JSON.parse(readFileSync(file, 'utf8'))
  api(cfg)
  if (Buffer.from(cfg.key, 'base64').length !== 32) throw Error('Invalid configuration.')
  return cfg
}
async function signIn(ui = false) {
  if (existsSync(file)) throw Error('Already paired. Use logout before signing in again.')
  mkdirSync(dir, { recursive: true, mode: 0o700 })
  if (process.platform !== 'win32') chmodSync(dir, 0o700)
  const attempt = login()
  if (ui) console.log('AP7 challenge ' + attempt.challenge)
  else console.log(
    'Open this on your trusted device and sign into the same Chimebar account as your Mac:\n' +
      origin +
      '/signin?collector=1&challenge=' +
      attempt.challenge,
  )
  const prompt = createInterface({ input: process.stdin, output: process.stdout })
  let code
  try {
    code = await prompt.question(ui ? '' : 'Paste the one-time code here, never in chat: ')
  } finally {
    prompt.close()
  }
  const cfg = await enroll(attempt, code, name, (fp) =>
    console.log(ui ? 'AP7 approve ' + attempt.id + ' ' + fp : 'On your Mac, review the collector request. Approve only if the fingerprint is ' + fp),
  )
  try {
    writeFileSync(file, JSON.stringify(cfg), { flag: 'wx', mode: 0o600 })
  } catch (e) {
    await remove(cfg).catch(() => {})
    throw e
  }
  console.log('Approved. Run node chimebar.mjs ' + (linux ? 'background' : 'start') + ' to publish local activity.')
}

async function run() {
  const cfg = credentials()
  const { reader } = await import('./sources.mjs')
  const read = reader()
  if (!linux) return start(cfg, read)
  chmodSync(dir, 0o700)
  const mode = process.env.AGENTPULSE_DETACHED === '1' ? 'background' : 'foreground'
  let connected = false, summary = 'Reading local activity…'
  const server = await control(socket,
    () => 'AgentPulse ' + mode + ' · PID ' + process.pid + ' · ' +
      (connected ? 'Connected' : 'Connecting') + '\n' + summary,
    () => process.emit('SIGTERM'))
  try {
    await start(cfg, async (changed, onStarts) => {
      const result = await read(changed, onStarts)
      summary = 'T3 Code: ' + result.t3Status + ' · Total sessions: ' + result.rows.length
      return result
    }, undefined, (online) => { connected = online })
  } finally {
    server.close()
  }
}

try {
  if (!linux && ['background', 'status', 'stop', 'enable', 'disable', 'boot'].includes(command))
    throw Error('Background controls require Linux. Use start for foreground monitoring.')
  switch (command) {
    case 'check': {
      const { reader } = await import('./sources.mjs')
      const read = reader()
      report(await read())
      break
    }
    case 'login':
    case 'login-ui':
      await signIn(command === 'login-ui')
      break
    case 'start':
      await run()
      break
    case 'disable':
    case 'enable': {
      const enable = command === 'enable'
      if (enable) {
        credentials()
        chmodSync(dir, 0o700)
      }
      const { installed, warnings } = auto.configure(enable, launcher)
      for (const warning of warnings) console.warn(warning)
      if (!enable) {
        console.log('Autostart disabled. Use stop to end current monitoring.')
        break
      }
      if (installed.includes('personalize'))
        console.log('Coder startup installed in ~/personalize. Requires template support.')
      if (installed.includes('.bashrc'))
        console.log('Bash fallback installed in ~/.bashrc for the first shell after restart.')
      console.log(displayStatus(await background(socket, launcher)))
      auto.record('manual')
      break
    }
    case 'boot':
    case 'background': {
      credentials()
      const result = await background(socket, launcher)
      auto.record(command === 'boot' && ['coder', 'bash'].includes(process.argv[3]) ? process.argv[3] : 'manual')
      console.log(displayStatus(result))
      break
    }
    case 'status': {
      console.log(auto.status())
      const status = await request(socket)
      console.log(displayStatus(status) || 'Collector is not running.')
      if (!status) process.exitCode = 1
      break
    }
    case 'stop':
      auto.record('paused')
      console.log(await stopBackground(socket))
      break
    case 'logout':
      if (linux) {
        auto.record('paused')
        await stopBackground(socket)
      }
      try {
        await remove(credentials())
      } catch (e) {
        if (!e.message.includes('(401)')) throw e
      }
      unlinkSync(file)
      if (linux && auto.status() !== 'Autostart off.') auto.configure(false)
      console.log('Collector signed out.')
      break
    default:
      console.log('node chimebar.mjs check | login [device name] | start | background | status | stop | enable | disable | logout')
  }
} catch (e) {
  console.error(
    'Chimebar: ' + (e.message.includes('://') ? 'Connection failed. Check your network.' : e.message),
  )
  process.exitCode = 1
}
