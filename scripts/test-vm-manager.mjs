// Run on Linux with the three bundled Collector resources in the supplied folder.
// No cloud calls, existing SSH sessions or real home-directory state.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

assert.equal(process.platform, 'linux')
const resources = process.argv[2]
const { version, hash } = JSON.parse(readFileSync(join(resources, 'Collector.json')))
const archive = readFileSync(join(resources, 'Collector.gz'))
const script = readFileSync(join(resources, 'CollectorManager.mjs'), 'utf8')
const home = mkdtempSync(join(tmpdir(), 'pulse-workspace-'))
const target = join(home, '.agentpulse', 'releases', version)
function command(action, input, error, expected = 'unpaired') {
  const args = ['--input-type=module', '-e', script, action, version, hash, 'test', expected]
  const result = spawnSync(process.execPath, args, {
    env: { HOME: home, PATH: process.env.PATH }, cwd: home, input, timeout: 10000, encoding: 'utf8',
  })
  const line = result.stdout.trim().split('\n').at(-1)
  if (error) {
    assert.equal(result.status, 1)
    assert.equal(line, 'AP7 error ' + error)
  } else {
    assert.equal(result.status, 0)
    assert.ok(line.startsWith('AP7 report '))
    return JSON.parse(line.slice(11))
  }
}
try {
  assert.equal(command('check').managed, false)
  command('install', Buffer.alloc(0), 'archive')
  command('install', archive, 'changed', 'different')
  assert.equal(existsSync(target), false)
  assert.equal(command('install', archive).managed, true)
  assert.equal(command('install', archive).newest, version)
  command('pair', 'invalid-code\n', 'pairing')
  assert.equal(existsSync(join(home, '.agentpulse', 'collector.json')), false)
  command('agents', archive, 'pairing')
  const pairing = join(home, '.agentpulse', 'collector.json')
  const device = '0b49ed5f-b447-4ef8-a33e-3105598104f6'
  writeFileSync(pairing, JSON.stringify({ device, account: 'local-fixture' }), { mode: 0o600 })
  command('connect-cursor', archive, 'changed')
  command('connect-cursor', Buffer.alloc(0), 'archive', device)
  const inspect = () => command('agents', archive, null, device).hooks
  assert.equal(existsSync(join(home, '.cursor')), false)
  const providers = ['cursor', 'gemini', 'opencode', 'copilot']
  assert.deepEqual(Object.keys(inspect()).sort(), [...providers].sort())
  assert.equal(existsSync(join(home, '.cursor')), false)
  for (const key of providers) {
    assert.equal(command('connect-' + key, archive, null, device).hooks[key], 'connected')
  }
  assert.ok(Object.values(inspect()).every(state => state === 'connected'))
  for (const key of providers) {
    assert.notEqual(command('disconnect-' + key, archive, null, device).hooks[key], 'connected')
  }
  rmSync(pairing)
  const extra = join(target, 'untouched.txt')
  writeFileSync(extra, 'private')
  command('remove', archive, 'modified')
  assert.equal(readFileSync(extra, 'utf8'), 'private')
  rmSync(extra)
  assert.equal(command('remove', archive).managed, false)
  assert.equal(existsSync(target), false)
  console.log('PASS: isolated Linux collector install, device guard, four optional agent hooks, invalid login and safe removal')
} finally {
  rmSync(home, { recursive: true, force: true })
}
