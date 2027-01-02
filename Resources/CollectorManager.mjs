// Executed on the selected Linux host via ssh. Only AP7 records are consumed
// by the Mac. Never return credentials, chat content or raw shell diagnostics.
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync,
  renameSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'
import { gunzipSync } from 'node:zlib'
import { createHash } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { createConnection } from 'node:net'

const [action, version, expected, name, expectedDevice] = process.argv.slice(1)
const home = homedir()
const state = join(home, '.agentpulse')
const root = join(state, 'releases')
const dest = join(root, version)
const config = join(state, 'collector.json')
const entry = join(dest, 'agentpulse.mjs')
const helper = join(state, 'startup.sh')
const socket = join(state, 'collector.sock')
const hash = bytes => createHash('sha256').update(bytes).digest('hex')
const stat = path => lstatSync(path, { throwIfNoEntry: false })
const fail = code => { throw Object.assign(Error(), { reason: code }) }
const semver = /^\d+\.\d+\.\d+$/
const compared = (a,b) => a.localeCompare(b, 'en', { numeric: true })
const read = path => JSON.parse(readFileSync(path, 'utf8'))

function packageVersion(folder) {
  try {
    const pkg = read(join(folder, 'package.json'))
    if (pkg.name === 'agentpulse-collector' && semver.test(pkg.version)) return pkg.version
  } catch {}
}

function checkDir(path) {
  const info = stat(path)
  if (info && (!info.isDirectory() || info.uid !== process.getuid() || info.mode & 0o022)) fail('unsafe')
}

async function running() {
  if (!stat(socket)) return ''
  if (!stat(socket).isSocket()) fail('unsafe')
  return new Promise((resolve, reject) => {
    const client = createConnection(socket)
    let text = ''
    client.setTimeout(3500, () => client.destroy(Error()))
    client.on('connect', () => client.write('status\n'))
    client.setEncoding('utf8').on('data', chunk => {
      text += chunk
      if (text.length > 2048) client.destroy(Error())
    })
    client.on('end', () => resolve(text))
    client.on('error', e => ['ENOENT', 'ECONNREFUSED'].includes(e.code) ? resolve('') : reject(e))
  })
}

async function inspect() {
  checkDir(state)
  checkDir(root)
  const info = stat(config)
  if (info && (!info.isFile() || info.uid !== process.getuid() || info.mode & 0o077)) fail('unsafe')
  const cfg = info ? read(config) : null
  if (info && (!cfg?.device || !cfg?.account)) fail('pairing')
  const output = await running()
  const match = output.match(/^AgentPulse (background|foreground) · PID (\d+) · (Connected|Connecting)/)
  if (output && !match) fail('busy')
  let active
  if (match) {
    const cmd = readFileSync('/proc/' + match[2] + '/cmdline', 'utf8').split('\0')
    const path = cmd.find(arg => arg.endsWith('/agentpulse.mjs'))
    if (path) active = packageVersion(dirname(path))
  }
  const versions = readdirSync(home).filter(f => /^(?:AgentPulse|Chimebar)-Collector(-\d+\.\d+\.\d+)?$/.test(f))
    .map(f => packageVersion(join(home, f)))
  if (existsSync(root)) versions.push(...readdirSync(root).filter(f => semver.test(f)).map(f => packageVersion(join(root,f))))
  const newest = versions.filter(Boolean).sort(compared).at(-1)
  const managed = stat(dest)?.isDirectory() && packageVersion(dest) === version && stat(entry)?.isFile() || false
  const startup = stat(helper)?.isFile() && readFileSync(helper,'utf8').startsWith('#!/bin/bash\n# AgentPulse workspace launcher v1\n') || false
  const last = join(state,'startup-state')
  const via = startup && stat(last)?.isFile() ? readFileSync(last,'utf8').trim().split(' ')[1] : undefined
  return { node: process.versions.node, managed, newest, active, startup, via,
    device: cfg?.device, accountHash: cfg ? hash(cfg.account) : undefined,
    running: !!match, foreground: match?.[1] === 'foreground', connected: match?.[3] === 'Connected',
    summary: output.split('\n')[1]?.slice(0,200) }
}

async function payload() {
  const parts = []
  let length = 0
  for await (const part of process.stdin) {
    if ((length += part.length) > 2_000_000) fail('archive')
    parts.push(part)
  }
  const bytes = Buffer.concat(parts)
  if (hash(bytes) !== expected) fail('archive')
  const files = JSON.parse(gunzipSync(bytes, {maxOutputLength: 8_000_000}))
  if (!files['agentpulse.mjs'] || !files['package.json']) fail('archive')
  for (const key of Object.keys(files)) {
    if (!key.split('/').every(s => /^[a-zA-Z0-9_@-][a-zA-Z0-9_.@-]*$/.test(s))) fail('archive')
  }
  return files
}

// Reject extra files, links and modified installations before removal.
function verify(files, folder = dest, prefix = '') {
  if (!stat(folder)?.isDirectory()) fail('modified')
  for (const file of readdirSync(folder)) {
    const path = join(folder, file)
    const key = prefix + file
    if (stat(path).isDirectory()) {
      if (!Object.keys(files).some(k => k.startsWith(key + '/'))) fail('modified')
      verify(files, path, key + '/')
    } else if (!stat(path).isFile() || !Object.hasOwn(files,key) ||
               readFileSync(path).toString('base64') !== files[key]) fail('modified')
  }
  if (!prefix && Object.keys(files).some(key => !stat(join(folder,key))?.isFile())) fail('modified')
}

function run(command) {
  const login = command === 'login-ui'
  const result = spawnSync(process.execPath, ['--disable-warning=ExperimentalWarning', entry, command, ...(login ? [name] : [])], {
    cwd: dest, stdio: login ? 'inherit' : ['ignore','pipe','pipe'], timeout: login ? 780000 : 25000,
  })
  if (result.status !== 0) fail(login ? 'pairing' : command)
  if (['enable','disable'].includes(command) && result.stderr.length) console.log('AP7 warning hooks')
}

async function main() {
  if (process.platform !== 'linux') fail('linux')
  const [major] = process.versions.node.split('.').map(Number)
  if (major < 24 && !(major === 22 && compared(process.versions.node, '22.23.3') >= 0)) fail('node')
  if (!semver.test(version) || !/^[a-f0-9]{64}$/.test(expected)) fail('archive')
  process.umask(0o077)
  const before = await inspect()
  let hooks
  if (action !== 'check') {
    if ((before.device || 'unpaired') !== expectedDevice) fail('changed')
    if (before.foreground || (before.running && !before.active)) fail('busy')
    if (before.newest && compared(before.newest,version) > 0) fail('newer')
    if (action === 'install') {
      const files = await payload()
      if (!stat(dest)) {
        mkdirSync(root, {recursive:true, mode:0o700})
        const temp = mkdtempSync(join(root,'.install-'))
        try {
          for (const [key, value] of Object.entries(files)) {
            mkdirSync(dirname(join(temp,key)), {recursive:true})
            writeFileSync(join(temp,key), Buffer.from(value,'base64'), {flag:'wx',mode:0o600})
          }
          if (packageVersion(temp) !== version) fail('archive')
          renameSync(temp,dest)
        } finally { if (existsSync(temp)) rmSync(temp,{recursive:true}) }
      }
      verify(files)
      if (before.device) {
        if (before.running && before.active !== version) run('stop')
        run(before.startup ? 'enable' : 'background')
      }
    } else {
      if (!before.managed) fail('missing')
      const change = /^(connect|disconnect)-(cursor|gemini|opencode|copilot)$/.exec(action)
      if (action === 'agents' || change) {
        if (!before.device) fail('pairing')
        // Only run the hook helper from the verified managed release. Never pass
        // a host-supplied command, config content or path back to the Mac.
        const files = await payload()
        if (!files['hooks.mjs']) fail('archive')
        verify(files)
        function invoke(...args) {
          const result = spawnSync(process.execPath, [join(dest, 'hooks.mjs'), ...args], {
            cwd: dest, encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'],
          })
          if (result.status !== 0) fail('hooks')
          return result.stdout
        }
        if (change) invoke(change[1] === 'connect' ? 'install' : 'remove', change[2])
        hooks = JSON.parse(invoke('status'))
      } else if (action === 'remove') {
        verify(await payload())
        if (before.running && before.active !== version) fail('busy')
        if (before.startup) run('disable')
        if (before.running) run('stop')
        rmSync(dest,{recursive:true})
      } else if (action === 'pair' && !before.device) {
        run('login-ui')
        run('background')
      } else if (['background','stop','enable','disable'].includes(action) && before.device) run(action)
      else fail('pairing')
    }
  }
  console.log('AP7 report ' + JSON.stringify({ ...await inspect(), hooks }))
}
main().catch(e => { console.log('AP7 error ' + (e.reason || 'failed')); process.exitCode = 1 })
