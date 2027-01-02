// Chimebar lifecycle adapter. No network, subprocess, log or transcript access.
// Providers can send prompts and tool details on stdin. Never persist the payload.
import { createHash, randomUUID } from 'node:crypto'
import { homedir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { existsSync, realpathSync, lstatSync, mkdirSync, readFileSync, readdirSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'

const providers = {
  cursor: ['Cursor', '.cursor/hooks.json', ['beforeSubmitPrompt', 'stop']],
  gemini: ['Gemini CLI', '.gemini/settings.json', ['BeforeAgent', 'Notification', 'AfterTool', 'AfterAgent', 'SessionEnd']],
  copilot: ['Copilot CLI', '.copilot/hooks/chimebar.json', ['userPromptSubmitted', 'agentStop', 'sessionEnd']],
  opencode: ['OpenCode', '.config/opencode/plugins/chimebar.js'],
}
const names = Object.values(providers).map(([name]) => name)
export const isHook = row => names.includes(row.source)
const root = home => join(home, '.local/share/chimebar')
const filename = (source, key) => createHash('sha256').update(source + '/' + key).digest('hex') + '.json'
const validID = id => typeof id === 'string' && /^[a-zA-Z0-9._:-]{1,160}$/.test(id)
const active = phase => phase === 'Running' || phase === 'Needs input'
const projectName = path => typeof path === 'string' ? Array.from(basename(path)).slice(0, 68).join('').replace(/[\x00-\x1f\x7f]/g, '') : ''
function read(path, limit = 1048576) {
  try {
    const stat = lstatSync(path)
    if (!stat.isFile() || stat.size > limit) throw Error('Unsupported file')
    return readFileSync(path, 'utf8')
  } catch (error) {
    if (error.code !== 'ENOENT') throw error
  }
}
function replace(path, data, previous) {
  if (data === previous) return
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
  const tmp = path + '.' + randomUUID()
  try {
    if (data != null) writeFileSync(tmp, data, { flag: 'wx', mode: 0o600 })
    if (read(path) !== previous) throw Error('File changed during setup')
    if (data == null) unlinkSync(path)
    else renameSync(tmp, path)
  } finally { try { unlinkSync(tmp) } catch {} }
}

function transition(provider, event, p) {
  switch (provider) {
    case 'cursor':
      if (event === 'beforeSubmitPrompt') return 'start'
      if (event === 'stop') {
        if (p.status === 'completed') return 'Completed'
        if (p.status === 'error') return 'Failed'
        if (p.status === 'aborted') return 'Stopped'
      }
      break
    case 'gemini':
      if (event === 'BeforeAgent') return 'start'
      if (event === 'Notification' && p.notification_type === 'ToolPermission') return 'Needs input'
      if (event === 'AfterTool') return 'resume'
      if (event === 'AfterAgent') return 'Completed'
      if (event === 'SessionEnd') return 'Stopped'
      break
    case 'copilot':
      if (event === 'userPromptSubmitted') return 'start'
      if (event === 'agentStop') return 'Completed'
      if (event === 'sessionEnd') return p.reason === 'error' ? 'Failed' : p.reason === 'complete' ? 'Completed' : 'Stopped'
      break
    case 'opencode':
      event = event.replace('.v2.', '.')
      if (event === 'session.status' && ['busy', 'retry'].includes(p.status?.type)) return 'busy'
      if (event === 'session.idle' || (event === 'session.status' && p.status?.type === 'idle')) return 'Completed'
      if (event === 'session.error') return p.error?.name === 'MessageAbortedError' ? 'Stopped' : 'Failed'
      if (['permission.asked', 'question.asked'].includes(event)) return 'Needs input'
      if (['permission.replied', 'question.replied', 'question.rejected'].includes(event)) return 'resume'
  }
}

export function record(provider, event, p, home = homedir(), now = Date.now() / 1000) {
  const action = transition(provider, event, p)
  if (!action) return
  const key = { cursor: p.conversation_id, gemini: p.session_id, copilot: p.sessionId, opencode: p.sessionID }[provider]
  if (!validID(key)) return
  const source = providers[provider][0]
  // A running CLI can retain its old hook list after the user disconnects.
  if (!existsSync(join(root(home), provider + '.enabled'))) return
  const dir = join(root(home), 'events')
  const path = join(dir, filename(source, key))
  const previous = read(path, 2048)
  const old = previous && JSON.parse(previous)
  const ongoing = old && active(old.phase) && now - old.updated < 21600
  const generation = provider === 'cursor' && validID(p.generation_id) ? p.generation_id : undefined
  if (old && (old.updated > now || (generation && old.generation && generation !== old.generation && action !== 'start'))) return
  if (action === 'start' && generation && generation === old?.generation) return
  if (action === 'resume' && (!ongoing || old.phase !== 'Needs input')) return
  if (action === 'busy' && ongoing && old.phase === 'Needs input') return
  if (action !== 'start' && action !== 'busy' && action !== 'Needs input' && !ongoing) return
  const phase = ['start', 'busy', 'resume'].includes(action) ? 'Running' : action
  if (ongoing && phase === old.phase && action !== 'start' && now - old.updated < 60) return
  const started = ongoing && action !== 'start' ? old.started : now
  const project = projectName(provider === 'cursor' ? p.workspace_roots?.[0] : p.cwd) || old?.project || ''
  replace(path, JSON.stringify({ version: 1, source, key, generation, project, phase, started, updated: now }), previous)
  if (!previous) {
    for (const file of readdirSync(dir)) {
      if (!/^[0-9a-f]{64}\.json$/.test(file)) continue
      const item = join(dir, file)
      try { if (now - lstatSync(item).mtimeMs / 1000 > 21600) unlinkSync(item) } catch {}
    }
  }
}

export function hookRows(home = homedir(), now = Date.now() / 1000) {
  const dir = join(root(home), 'events')
  const rows = []
  let files
  try { files = readdirSync(dir) } catch { return rows }
  for (const file of files.filter(f => /^[0-9a-f]{64}\.json$/.test(f)).slice(0, 1024)) {
    try {
      const r = JSON.parse(read(join(dir, file), 2048))
      const { source, key, phase, project, started, updated } = r
      if (r.version !== 1 || !isHook(r) || !validID(key) || filename(source, key) !== file ||
          !['Running','Needs input','Stopped','Completed','Failed'].includes(phase) ||
          !Number.isFinite(started) || !Number.isFinite(updated) || started < 0 || started > updated ||
          updated > now + 60 || now - updated > (active(phase) ? 21600 : 900) || projectName(project) !== project) continue
      rows.push({ source, key, phase, project, started, updated, name: source + ' · ' + key.slice(-8) })
    } catch { /* Isolate a missing or malformed session. */ }
  }
  return rows
}

function plugin(helper) {
  return `// Chimebar managed plugin
export const Chimebar = async ({ directory }) => {
  const children = new Set()
  return { event: async ({ event: { type, properties } }) => {
    try {
      if (type === 'session.created' && properties.info?.parentID) children.add(properties.info.id)
      if (!properties.sessionID || children.has(properties.sessionID)) return
      const { record } = await import(${JSON.stringify(pathToFileURL(helper).href)})
      record('opencode', type, { sessionID: properties.sessionID, status: properties.status, error: properties.error, cwd: directory })
    } catch {}
  } }
}
`
}

const quote = value => "'" + value.replaceAll("'", "'\\''") + "'"
function config(provider, before, helper, install, receipt) {
  if (provider === 'opencode') {
    const content = plugin(helper)
    if (before != null && before !== content) throw Error('Plugin conflict')
    return { data: install ? content : undefined, managed: before != null }
  }
  const doc = before === undefined ? {} : JSON.parse(before)
  const object = value => value && typeof value === 'object' && !Array.isArray(value)
  if (!object(doc) || ('hooks' in doc && !object(doc.hooks))) throw Error('Unsupported settings')
  const original = receipt ?? {
    created: before === undefined,
    version: 'version' in doc, hooks: 'hooks' in doc,
    empty: providers[provider][2].filter(key => Array.isArray(doc.hooks?.[key]) && !doc.hooks[key].length),
  }
  if (provider !== 'gemini') {
    if ('version' in doc && doc.version !== 1) throw Error('Unsupported version')
    doc.version = 1
  }
  doc.hooks ??= {}
  let managed = false
  const node = process.argv0.startsWith('/') ? process.argv0 : process.execPath
  for (const event of providers[provider][2]) {
    const list = event in doc.hooks ? doc.hooks[event] : []
    if (!Array.isArray(list)) throw Error('Unsupported hook list')
    const suffix = ' ' + quote(helper) + ' record ' + provider + ' ' + event
    const entry = command => provider === 'cursor' ? { command }
      : provider === 'copilot' ? { type: 'command', bash: command }
      : { hooks: [{ name: 'chimebar-' + event, type: 'command', command }] }
    const others = list.filter(item => {
      const command = item?.command ?? item?.bash ?? item?.hooks?.[0]?.command
      if (typeof command !== 'string' || !command.endsWith(suffix)) return true
      if (JSON.stringify(entry(command)) !== JSON.stringify(item)) throw Error('Edited hook')
      managed = true
      return false
    })
    if (install) others.push(entry(quote(node) + suffix))
    if (others.length || original.empty.includes(event)) doc.hooks[event] = others
    else if (list.length) delete doc.hooks[event]
  }
  if (!Object.keys(doc.hooks).length && !original.hooks) delete doc.hooks
  if (!install && !original.version && provider !== 'gemini') delete doc.version
  const removeFile = !install && original.created && !Object.keys(doc).length
  return { data: removeFile ? undefined : JSON.stringify(doc, null, 2) + '\n', managed, original }
}

const self = fileURLToPath(import.meta.url)
export function configure(provider, operation, home = homedir()) {
  if (!Object.hasOwn(providers, provider)) throw Error('Unknown provider')
  const path = join(home, providers[provider][1])
  const helper = join(root(home), 'hooks.mjs')
  const before = read(path)
  const enabled = join(root(home), provider + '.enabled')
  const marker = read(enabled)
  const receipt = marker && JSON.parse(marker)
  const { data: clean, managed, original } = config(provider, before, helper, false, receipt)
  if (operation === 'status') return managed && !!marker && existsSync(helper)
  if (operation === 'install') {
    const { data: next } = config(provider, before, helper, true, receipt)
    mkdirSync(join(root(home), 'events'), { recursive: true, mode: 0o700 })
    const existing = read(helper)
    if (existing != null && !existing.startsWith('// Chimebar lifecycle adapter.')) throw Error('Helper conflict')
    replace(helper, read(self), existing)
    replace(path, next, before)
    replace(enabled, JSON.stringify(original ?? {}), marker)
  } else if (operation === 'remove') {
    if (managed) replace(path, clean, before)
    replace(enabled, undefined, marker)
    for (const row of hookRows(home).filter(r => r.source === providers[provider][0])) {
      try { unlinkSync(join(root(home), 'events', filename(row.source, row.key))) } catch {}
    }
  } else throw Error('Unknown operation')
}

if (import.meta.main ?? (process.argv[1] && realpathSync(process.argv[1]) === self)) {
  const [, , operation, provider, event] = process.argv
  if (operation === 'record') {
    try {
      let data = ''
      process.stdin.setEncoding('utf8')
      for await (const chunk of process.stdin) {
        if (data.length <= 1048576) data += chunk
      }
      if (data.length <= 1048576) record(provider, event, JSON.parse(data))
    } catch {}
    // Cursor requires a non-blocking response to the user's own submission.
    // Never register a tool approval hook or request a follow-up turn.
    const submitted = provider === 'cursor' && event === 'beforeSubmitPrompt'
    console.log(JSON.stringify(submitted ? { continue: true } : {}))
  } else if (operation === 'status') {
    const result = {}
    for (const key of Object.keys(providers)) {
      try {
        const home = homedir()
        const paths = [join(home, dirname(providers[key][1]))]
        if (key === 'cursor') paths.push('/Applications/Cursor.app', join(home, 'Applications/Cursor.app'))
        else {
          if (key === 'copilot') paths.push(join(home, '.copilot'))
          if (key === 'opencode') paths.push(join(home, '.config/opencode'), join(home, '.opencode/bin/opencode'))
          for (const dir of (process.env.PATH ?? '').split(':').filter(d => d.startsWith('/'))) paths.push(join(dir, key))
        }
        result[key] = configure(key, 'status') ? 'connected' : paths.some(p => existsSync(p)) ? 'available' : 'missing'
      }
      catch { result[key] = 'conflict' }
    }
    console.log(JSON.stringify(result))
  } else {
    try { configure(provider, operation) }
    catch {
      console.error('Could not update hooks. Check permissions, existing hook files and JSON syntax.')
      process.exitCode = 1
    }
  }
}
