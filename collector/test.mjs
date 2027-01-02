import assert from 'node:assert/strict'
import { createDecipheriv, randomBytes, randomUUID } from 'node:crypto'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { DatabaseSync } from 'node:sqlite'
import { claudeRows, codexRows, t3Row, select, reader, t3Runtime } from './sources.mjs'
import { background, control, request, stopBackground } from './background.mjs'
import { login, seal, api, origin } from './account.mjs'

const now = Date.now() / 1000
const env = randomUUID()
const t = {
  threadId: 'mcp:x',
  status: 'running',
  title: 'Test',
  latestRunId: 'a',
  updatedAt: new Date().toISOString(),
  link: 'https://app.t3.codes/threads/' + env + '/mcp%3Ax?prompt=discard',
}
const run = { run_id: 'a', started: new Date(Date.now() - 10000).toISOString() }
const row = t3Row(t, 'Test', run)
assert.equal(row.t3Environment, env)
assert.equal(t3Row({ ...t, link: 'https://example.org' }, 'Test', run).t3Environment, undefined)
assert.equal(t3Row({ ...t, waitingForInput: true }, 'Test', run).phase, 'Needs input')
assert.equal(t3Row({ ...t, relationshipToParent: 'subagent' }, 'Test', run), undefined)
assert.equal(select([row, row, { ...row, source: 'Codex' }], new Set([row.key]), now).length, 1)
assert.equal(
  select(
    [
      t3Row({ ...t, status: 'cancelled' }, 'Test', {
        ...run,
        completed_at: new Date(Date.now() - 901000).toISOString(),
      }),
    ],
    new Set(),
    now,
  ).length,
  0,
)
let prior = new Map()
for (const [state, expect] of [
  ['done', undefined],
  ['working', 'Running'],
  ['blocked', 'Needs input'],
  ['done', 'Completed'],
]) {
  prior = claudeRows([{ sessionId: 'test', state }], prior, now)
  assert.equal(prior.get('test')?.phase, expect)
}
assert.equal(claudeRows([], prior, now + 901).size, 0)
const dir = mkdtempSync(join(tmpdir(), 'pulse-'))
try {
  const db = new DatabaseSync(join(dir, 'state_5.sqlite'))
  db.exec(`CREATE TABLE threads(id,cwd,name,archived,agent_role,attached_thread_parent_id,source,originator);
     INSERT INTO threads VALUES ('example','/src/Repo','Task',0,NULL,NULL,'cli','codex'),
     ('ignored','/src/Repo','Duplicate',0,NULL,NULL,'cli','t3code');`)
  db.close()
  const history = new DatabaseSync(join(dir, 'thread_history_1.sqlite'))
  history.exec(`CREATE TABLE thread_turns(thread_id,status,started_at,completed_at,rollout_ordinal);
    INSERT INTO thread_turns VALUES ('example','completed',1,2,1),('example','inProgress',3,NULL,2),
       ('ignored','inProgress',4,NULL,1);`)
  history.close()
  const rows = codexRows(dir)
  assert.equal(rows.length, 1)
  assert.equal(rows[0].phase, 'Running')
  assert.equal(rows[0].started, 3)
} finally {
  rmSync(dir, { recursive: true, force: true })
}
// Reproduce T3's desktop-managed SSH layout with no installed t3 launcher.
if (process.platform !== 'win32') {
  const home = mkdtempSync(join(tmpdir(), 'pulse-t3-'))
  const root = join(home, '.t3'), user = join(root, 'userdata')
  const version = '0.1.18-nightly.20261226.6805'
  const dir = join(root, 'runtime', 'versions', version)
  const runtime = join(user, 'server-runtime.json')
  const originalPath = process.env.PATH
  try {
    process.env.PATH = home
    mkdirSync(dir, { recursive: true })
    mkdirSync(user)
    const read = reader(home, root)
    assert.match((await read()).t3Status, /index not found/)
    const db = new DatabaseSync(join(user, 'statev2.sqlite'))
    db.exec(`CREATE TABLE projection_projects(project_id,title,deleted_at,archived_at);
      INSERT INTO projection_projects VALUES ('p','Test',NULL,NULL);
      CREATE TABLE orchestration_v2_projection_threads(project_id,thread_id,deleted_at,archived_at);
      CREATE TABLE orchestration_v2_projection_runs(thread_id,run_id,status,payload_json,completed_at,ordinal);
      CREATE TABLE orchestration_v2_projection_runtime_requests(thread_id,status);
      CREATE TABLE orchestration_v2_projection_provider_threads(payload_json);
      INSERT INTO orchestration_v2_projection_threads VALUES ('p','mcp:x',NULL,NULL);
      INSERT INTO orchestration_v2_projection_runs VALUES ('mcp:x','a','running','{}',NULL,1);`)
    db.close()
    writeFileSync(runtime, JSON.stringify({ serverVersion: version }))
    writeFileSync(join(dir, 't3'), `#!/bin/sh
[ "$*" = "thread list --project p --json" ] && [ "$T3CODE_HOME" = "$HOME/.t3" ] || exit 1
printf '%s\\n' '${JSON.stringify([t])}'
`, { mode: 0o700 })
    assert.match((await read()).t3Status, /CLI not found/)
    writeFileSync(join(dir, '.install-complete'), version + '\n')
    assert.equal(t3Runtime(home, root).file, join(dir, 't3'))
    const oldHome = process.env.HOME
    process.env.HOME = home
    let result
    try { result = await read() } finally { process.env.HOME = oldHome }
    assert.match(result.t3Status, /versioned runtime · 1\/1 projects read · 1 sessions/)
    assert.equal(result.rows[0].phase, 'Running')
    assert.equal(result.rows[0].t3Environment, env)
    writeFileSync(runtime, JSON.stringify({ serverVersion: '../invalid' }))
    assert.equal(t3Runtime(home, root).type, 'PATH')
    assert.deepEqual((await read(new Set(['claude']))).rows, result.rows)
    assert.match((await read()).t3Status, /CLI not found/)
    // An event can arrive during a CLI read. Verify that a new top-level
    // session is published first, and a failed CLI doesn't leave it running.
    const metadata = new DatabaseSync(join(user, 'statev2.sqlite'))
    metadata.exec(`ALTER TABLE orchestration_v2_projection_threads ADD COLUMN title;
      ALTER TABLE orchestration_v2_projection_threads ADD COLUMN payload_json;
      INSERT INTO orchestration_v2_projection_threads VALUES
        ('p','new',NULL,NULL,'New task','{"lineage":{}}'),
        ('p','child',NULL,NULL,'Hidden','{"lineage":{"relationshipToParent":"subagent"}}');
      INSERT INTO orchestration_v2_projection_runs
        SELECT thread_id,'b','running',json_object('startedAt','${new Date().toISOString()}'),NULL,1
        FROM orchestration_v2_projection_threads WHERE thread_id IN ('new','child')`)
    metadata.close()
    let early
    const lookup = read(new Set(['t3']), (rows) => { early = rows })
    assert.deepEqual(early.map((r) => r.name), ['New task'])
    assert.deepEqual((await lookup).rows, [])
    mkdirSync(join(root, 'bin'))
    writeFileSync(join(root, 'bin', 't3'), '#!/bin/sh\nexit 1\n', { mode: 0o700 })
    assert.match((await read()).t3Status, /thread list unavailable/)
    console.log('PASS: SSH-managed T3 runtime, missing CLI, version change and diagnostics')
  } finally {
    process.env.PATH = originalPath
    rmSync(home, { recursive: true, force: true })
  }
}

const attempt = login()
assert.match(attempt.fingerprint, /^[A-F0-9]{4} [A-F0-9]{4}$/)
assert.throws(() => api({ token: attempt.token, account: 'bad' }))
const key = randomBytes(32)
const data = seal({ key: key.toString('base64'), device: randomUUID(), name: 'VM' }, [row])
const dec = createDecipheriv('aes-256-gcm', key, data.subarray(0, 12))
dec.setAuthTag(data.subarray(-16))
const content = JSON.parse(Buffer.concat([dec.update(data.subarray(12, -16)), dec.final()]))
assert.equal(content.rows[0].t3Environment, env)
assert.equal(JSON.stringify(content).includes('discard'), false)
console.log('PASS: T3, Claude, Codex, deduplication, expiry and encrypted snapshots')

// Run the actual publisher against a loopback-only server. No account, external
// connection, command execution or user session data is needed.
const { WebSocketServer } = await import('ws')
const { once } = await import('node:events')
const { start, sessionEvents } = await import('./publish.mjs')
const fixture = mkdtempSync(join(tmpdir(), 'chimebar-events-'))
const userdata = join(fixture, 'userdata')
mkdirSync(userdata)
let written, detected
const changes = new DatabaseSync(join(userdata, 'statev2.sqlite'))
changes.exec('PRAGMA journal_mode=WAL; CREATE TABLE events(id INTEGER);')
const relay = new WebSocketServer({ host: '127.0.0.1', port: 0 })
await once(relay, 'listening')
const cfg = {
  device: randomUUID(),
  account: attempt.challenge,
  name: 'Fixture',
  token: attempt.token,
  key: key.toString('base64'),
}
assert.equal(new URL(api(cfg).endpoint).host, 'agentpulse-accounts.nozma-knows.workers.dev')
assert.equal(new URL(api({ ...cfg, issuedBy: origin }).endpoint).host, new URL(origin).host)
assert.throws(() => api({ ...cfg, issuedBy: 'https://other.example' }))
let frames = 0
const deadline = setTimeout(() => {
  console.error('Transport timeout')
  process.exit(1)
}, 10000)
relay.on('connection', (socket, request) => {
  assert.equal(request.headers.authorization, 'Bearer ' + cfg.token)
  socket.on('message', (data, binary) => {
    assert.equal(binary, true)
    const dec = createDecipheriv('aes-256-gcm', key, data.subarray(0, 12))
    dec.setAuthTag(data.subarray(-16))
    const plain = JSON.parse(Buffer.concat([dec.update(data.subarray(12, -16)), dec.final()]))
    assert.equal(plain.rows[0].t3Environment, env)
    if (++frames === 1) socket.send('refresh')
    else if (frames === 2) {
      written = performance.now()
      for (let i = 0; i < 8; ++i) changes.exec('INSERT INTO events DEFAULT VALUES')
    } else {
      detected = performance.now() - written
      assert.equal(plain.rows[0].name, 'New session')
      socket.close(4001, 'Device removed')
    }
  })
})
await assert.rejects(
  start(
    cfg,
    async (changed) => {
      if (changed) assert.deepEqual(changed, new Set(['t3']))
      return { available: ['T3 Code'], rows: [changed ? { ...row, key: 'new', name: 'New session' } : row] }
    },
    'http://127.0.0.1:' + relay.address().port,
    undefined,
    () => sessionEvents(fixture, fixture, join(fixture, 'codex')),
  ),
  /not authorized/,
)
changes.close()
rmSync(fixture, { recursive: true, force: true })
assert.equal(frames, 3)
assert.ok(detected < 2000)
console.log('PASS: file event to encrypted loopback frame in', Math.round(detected), 'ms')
clearTimeout(deadline)
relay.close()
console.log('PASS: authenticated WebSocket, refresh and device removal')

if (process.platform !== 'win32') {
  const temp = mkdtempSync(join('/tmp', 'pulse-service-'))
  const path = join(temp, 'test.sock')
  const fixture = join(temp, 'fixture.mjs')
  const module = new URL('./background.mjs', import.meta.url).href
  writeFileSync(fixture, `
    import { control } from ${JSON.stringify(module)}
    const service = await control(${JSON.stringify(path)}, () => 'worker ' + process.pid, () => service.close())
  `)
  try {
    assert.equal(await request(path), null)
    const first = await background(path, fixture)
    assert.match(first, /^worker [0-9]+$/)
    assert.equal(await background(path, fixture), first)
    await assert.rejects(control(path, () => '', () => {}), /already running/)
    assert.equal(await request(path), first)
    await stopBackground(path)
    assert.equal(await request(path), null)
    assert.notEqual(await background(path, fixture), first)
    console.log('PASS: detached collector lifecycle, single instance, status and restart')
  } finally {
    await stopBackground(path)
    rmSync(temp, { recursive: true, force: true })
  }
}

if (process.platform !== 'win32') {
  const { startup } = await import('./autostart.mjs')
  const { execFileSync } = await import('node:child_process')
  const { existsSync, readFileSync, statSync, symlinkSync, unlinkSync } = await import('node:fs')
  const home = mkdtempSync(join(tmpdir(), "pulse startup '"))
  const dir = join(home, '.agentpulse')
  const bash = join(home, '.bashrc')
  const coder = join(home, 'personalize')
  const fixture = join(home, 'fixture.mjs')
  const output = join(home, 'source')
  const original = '#!/usr/bin/env bash\nexport KEEP_THIS=1\n'
  let boot = 'first'
  const auto = startup(home, () => boot)
  const env = { HOME: home, PATH: '/usr/bin:/bin' }
  try {
    mkdirSync(dir, { mode: 0o700 })
    writeFileSync(coder, original, { mode: 0o700 })
    writeFileSync(fixture, `import {writeFileSync} from 'node:fs'
      writeFileSync(process.env.HOME + '/source', process.argv.slice(2).join(' '))`)
    assert.deepEqual(auto.configure(true, fixture).warnings, [])
    const once = readFileSync(coder, 'utf8')
    auto.configure(true, fixture)
    assert.equal(readFileSync(coder, 'utf8'), once)
    assert.equal(statSync(coder).mode & 0o777, 0o700)
    execFileSync('/bin/bash', [coder], { env })
    assert.ok(!existsSync(output))
    writeFileSync(join(dir, 'collector.json'), '{}')
    execFileSync('/bin/bash', [coder], { env })
    assert.equal(readFileSync(output, 'utf8'), 'boot coder')
    execFileSync('/bin/bash', [bash], { env })
    assert.equal(readFileSync(output, 'utf8'), 'boot bash')
    auto.record('paused')
    assert.match(auto.status(), /paused/)
    boot = 'second'
    assert.match(auto.status(), /waiting/)
    writeFileSync(bash, 'export AFTER=1\n', { flag: 'a' })
    auto.configure(false)
    assert.equal(readFileSync(bash, 'utf8'), 'export AFTER=1\n')
    assert.equal(readFileSync(coder, 'utf8'), original)
    assert.equal(auto.status(), 'Autostart off.')
    unlinkSync(bash)
    symlinkSync(coder, bash)
    assert.equal(auto.configure(true, fixture).warnings.length, 1)
    writeFileSync(coder, readFileSync(coder, 'utf8').replace('startup.sh', 'edited.sh'))
    assert.equal(auto.configure(false).warnings.length, 2)
    assert.match(readFileSync(coder, 'utf8'), /edited.sh/)
    assert.ok(!existsSync(join(dir, 'startup.sh')))
    console.log('PASS: Coder startup, Bash fallback, unpaired skip, idempotence and safe removal')
  } finally {
    rmSync(home, { recursive: true, force: true })
  }
}

// Exercise the actual generated commands, including quoting and a separate
// OpenCode plugin module. Never consult the user's real agent settings.
{
  const { configure, hookRows } = await import('./hooks.mjs')
  const { readFileSync, existsSync, readdirSync, symlinkSync } = await import('node:fs')
  const { execFileSync } = await import('node:child_process')
  const { pathToFileURL } = await import('node:url')
  const home = mkdtempSync(join(tmpdir(), "Chimebar's hooks "))
  const file = part => join(home, part)
  const json = part => JSON.parse(readFileSync(file(part), 'utf8'))
  const session = id => hookRows(home).find(row => row.key === id)
  const command = (cmd, payload) => {
    const response = execFileSync('/bin/sh', ['-c', cmd], {
      env: { HOME: home, PATH: process.env.PATH }, cwd: home, input: JSON.stringify(payload), encoding: 'utf8',
    })
    const submitted = cmd.endsWith(' record cursor beforeSubmitPrompt')
    assert.deepEqual(JSON.parse(response), submitted ? { continue: true } : {})
  }
  try {
    const user = { theme: 'dark', hooks: { BeforeAgent: [{ hooks: [{ type: 'command', command: 'other' }] }] } }
    mkdirSync(file('.gemini'))
    writeFileSync(file('.gemini/settings.json'), JSON.stringify(user))
    const paths = ['.cursor/hooks.json', '.gemini/settings.json', '.copilot/hooks/chimebar.json', '.config/opencode/plugins/chimebar.js']
    for (const provider of ['cursor','gemini','copilot','opencode']) {
      assert.equal(configure(provider, 'status', home), false)
      configure(provider, 'install', home)
      configure(provider, 'install', home)
      assert.equal(configure(provider, 'status', home), true)
    }
    const cursor = json(paths[0]).hooks
    const gemini = json(paths[1]).hooks
    const copilot = json(paths[2]).hooks
    assert.equal(cursor.stop.length, 1)
    assert.equal(gemini.BeforeAgent.length, 2)
    const payload = { cwd: '/private/Example', prompt: 'discard', prompt_response: 'discard', tool_input: 'discard' }
    const c = { ...payload, conversation_id: 'cursor1', generation_id: 'a', workspace_roots: ['/private/Example'] }
    command(cursor.beforeSubmitPrompt[0].command, { prompt: 'discard' })
    assert.equal(hookRows(home).length, 0)
    command(cursor.beforeSubmitPrompt[0].command, c)
    assert.equal(session('cursor1').phase, 'Running')
    command(cursor.stop[0].command, { ...c, status: 'error' })
    assert.equal(session('cursor1').phase, 'Failed')
    command(cursor.beforeSubmitPrompt[0].command, { ...c, generation_id: 'b' })
    command(cursor.stop[0].command, { ...c, status: 'completed' })
    assert.equal(session('cursor1').phase, 'Running')
    command(cursor.stop[0].command, { ...c, generation_id: 'b', status: 'aborted' })
    assert.equal(session('cursor1').phase, 'Stopped')
    const g = { ...payload, session_id: 'gem1' }
    command(gemini.BeforeAgent[1].hooks[0].command, g)
    command(gemini.Notification[0].hooks[0].command, { ...g, notification_type: 'ToolPermission' })
    assert.equal(session('gem1').phase, 'Needs input')
    const start = session('gem1').started
    command(gemini.AfterTool[0].hooks[0].command, g)
    assert.equal(session('gem1').phase, 'Running')
    command(gemini.AfterAgent[0].hooks[0].command, g)
    command(gemini.SessionEnd[0].hooks[0].command, g)
    assert.equal(session('gem1').phase, 'Completed')
    assert.equal(session('gem1').started, start)
    const cp = { ...payload, sessionId: 'cop1' }
    command(copilot.userPromptSubmitted[0].bash, cp)
    assert.equal(session('cop1').phase, 'Running')
    command(copilot.agentStop[0].bash, cp)
    assert.equal(session('cop1').phase, 'Completed')
    const { Chimebar } = await import(pathToFileURL(file(paths[3])))
    const plugin = await Chimebar({ directory: '/private/Example' })
    const emit = (type, properties = {}) => plugin.event({ event: { type, properties: { sessionID: 'open1', ...properties } } })
    // Run the generated plugin in the isolated home, not the test runner's.
    const prevHome = process.env.HOME
    try {
      process.env.HOME = home
      await emit('session.created', { info: { id: 'sub', parentID: 'open1' } })
      await emit('session.status', { sessionID: 'sub', status: { type: 'busy' } })
      assert.equal(session('sub'), undefined)
      await emit('session.status', { status: { type: 'busy' } })
      await emit('permission.asked')
      assert.equal(session('open1').phase, 'Needs input')
      await emit('permission.replied')
      assert.equal(session('open1').phase, 'Running')
      await emit('session.error', { error: { message: 'discard' } })
      await emit('session.idle')
      assert.equal(session('open1').phase, 'Failed')
    } finally {
      if (prevHome === undefined) delete process.env.HOME
      else process.env.HOME = prevHome
    }
    const rows = (await reader(home)(new Set(['hooks']))).rows
    assert.equal(rows.length, 4)
    assert.equal(hookRows(home, Date.now()/1000 + 901).length, 0)
    assert.ok(rows.every(r => r.project === 'Example'))
    for (const name of readdirSync(file('.local/share/chimebar/events'))) {
      assert.doesNotMatch(readFileSync(file('.local/share/chimebar/events/' + name), 'utf8'), /private|discard|prompt|tool_input/)
    }
    const raw = seal({ key: key.toString('base64'), device: randomUUID(), name:'VM' }, [row, ...rows])
    const decoder = createDecipheriv('aes-256-gcm', key, raw.subarray(0, 12))
    decoder.setAuthTag(raw.subarray(-16))
    const update = JSON.parse(Buffer.concat([decoder.update(raw.subarray(12, -16)), decoder.final()]))
    assert.equal(update.rows.length, 1)
    assert.deepEqual(update.extraRows, rows)
    assert.doesNotMatch(JSON.stringify(update.extraRows), /private|discard|prompt|tool_input/)
    for (const provider of ['gemini','cursor','opencode','copilot']) {
      configure(provider, 'remove', home)
      configure(provider, 'remove', home)
      assert.equal(configure(provider, 'status', home), false)
    }
    command(gemini.BeforeAgent[1].hooks[0].command, g)
    assert.deepEqual(hookRows(home), [])
    assert.deepEqual(json(paths[1]), user)
    assert.equal(existsSync(file(paths[0])), false)
    assert.equal(existsSync(file(paths[2])), false)
    assert.equal(existsSync(file(paths[3])), false)
    writeFileSync(file(paths[0]), 'invalid')
    assert.throws(() => configure('cursor', 'install', home))
    assert.equal(readFileSync(file(paths[0]), 'utf8'), 'invalid')
    symlinkSync(file(paths[0]), file(paths[2]))
    assert.throws(() => configure('copilot','install',home))
    writeFileSync(file(paths[3]), 'unrelated plugin')
    assert.throws(() => configure('opencode','install',home))
    assert.equal(readFileSync(file(paths[3]), 'utf8'), 'unrelated plugin')
  } finally { rmSync(home, { recursive: true, force: true }) }
  console.log('PASS: four opt-in integrations, privacy, lifecycle, removal and legacy sync')
}
