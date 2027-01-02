import { hookRows } from './hooks.mjs'
import { DatabaseSync } from 'node:sqlite'
import { join, basename, resolve } from 'node:path'
import { accessSync, constants, existsSync, readFileSync } from 'node:fs'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { homedir } from 'node:os'
const exec = promisify(execFile)
const phases = ['Needs input', 'Failed', 'Running', 'Queued', 'Waiting', 'Completed', 'Stopped']
const active = (phase) => ['Needs input', 'Running', 'Queued', 'Waiting'].includes(phase)
const date = (value) => (typeof value === 'string' ? Date.parse(value) / 1000 : NaN)
const clip = (value, length) =>
  Array.from(String(value ?? ''))
    .slice(0, length)
    .join('')
const sidecar = (path, read) => {
  const db = new DatabaseSync(path, {
    readOnly: true,
    allowExtension: false,
    enableDoubleQuotedStringLiterals: false,
  })
  try {
    db.exec('PRAGMA query_only = ON; PRAGMA trusted_schema = OFF; PRAGMA busy_timeout=500;')
    return read(db)
  } finally {
    db.close()
  }
}

export function t3Row(t, project, run) {
  const phase = t.waitingForInput
    ? 'Needs input'
    : t.relationshipToParent === 'subagent'
      ? null
      : t.blockedOnThreadWait
        ? 'Waiting'
        : {
            running: 'Running',
            starting: 'Running',
            working: 'Running',
            preparing: 'Running',
            waiting: 'Waiting',
            blocked: 'Waiting',
            queued: 'Queued',
            completed: 'Completed',
            cancelled: 'Stopped',
            interrupted: 'Stopped',
            failed: 'Failed',
          }[t.status]
  if (!phases.includes(phase) || (!active(phase) && (t.snoozed || t.settled))) return
  const match = run?.run_id === t.latestRunId ? run : undefined
  const stamp = date(match?.started)
  const updated = active(phase) ? date(t.updatedAt) || stamp : date(match?.completed_at)
  let t3Environment
  try {
    const url = new URL(t.link)
    const [empty, route, env, key, ...extra] = url.pathname.split('/')
    if (
      url.origin === 'https://app.t3.codes' &&
      !url.username &&
      !url.password &&
      !empty &&
      !extra.length &&
      route === 'threads' &&
      /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(env) &&
      decodeURIComponent(key) === t.threadId
    )
      t3Environment = env
  } catch {}
  return {
    source: 'T3 Code',
    key: t.threadId,
    name: t.title || 'Untitled thread',
    project,
    phase,
    updated,
    started: Number.isFinite(stamp) ? stamp : undefined,
    t3Environment,
  }
}

export function codexRows(dir) {
  return sidecar(join(dir, 'state_5.sqlite'), (db) => {
    const threads = db
      .prepare(
        `SELECT id,cwd,name FROM threads WHERE archived=0 AND agent_role IS NULL
        AND attached_thread_parent_id IS NULL AND source IN ('cli','vscode','exec')
        AND lower(coalesce(originator,'')) NOT LIKE 't3%'`,
      )
      .all()
    if (!threads.length) return []
    return sidecar(join(dir, 'thread_history_1.sqlite'), (history) => {
      const turn = history.prepare(
        'SELECT status,started_at,completed_at FROM thread_turns WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1',
      )
      const rows = []
      for (const t of threads) {
        const last = turn.get(t.id)
        const phase = {
          inProgress: 'Running',
          completed: 'Completed',
          failed: 'Failed',
          interrupted: 'Stopped',
        }[last?.status]
        if (!phase) continue
        rows.push({
          source: 'Codex',
          key: t.id,
          name: t.name || 'Session ' + t.id.slice(0, 8),
          project: basename(t.cwd || '') || 'Local project',
          phase,
          started: last.started_at,
          updated: active(phase) ? last.started_at : last.completed_at,
        })
      }
      return rows
    })
  })
}

function projection(path, previous, now) {
  return sidecar(path, (db) => {
    const projects = db
      .prepare(
        'SELECT project_id,title FROM projection_projects WHERE deleted_at IS NULL AND archived_at IS NULL',
      )
      .all()
    const runs = new Map(),
      byProject = new Map()
    for (const r of db
      .prepare(
        `SELECT t.project_id, r.thread_id,r.run_id,r.status,
        json_extract(r.payload_json,'$.startedAt') AS started,r.completed_at,
        EXISTS(SELECT 1 FROM orchestration_v2_projection_runtime_requests q
          WHERE q.thread_id=t.thread_id AND q.status='pending') AS pending
      FROM orchestration_v2_projection_threads t
      JOIN orchestration_v2_projection_runs r ON r.rowid=(SELECT rowid FROM orchestration_v2_projection_runs
        WHERE thread_id=t.thread_id ORDER BY ordinal DESC LIMIT 1)
      WHERE t.deleted_at IS NULL AND t.archived_at IS NULL ORDER BY t.thread_id`,
      )
      .all()) {
      runs.set(r.thread_id, r)
      if (!byProject.has(r.project_id)) byProject.set(r.project_id, [])
      byProject.get(r.project_id).push(r)
    }
    const native = new Set(
      db
        .prepare(
          `SELECT json_extract(payload_json,'$.nativeThreadRef.nativeId') AS id
      FROM orchestration_v2_projection_provider_threads`,
        )
        .all()
        .map((r) => r.id),
    )
    // Read titles only for fresh top-level starts in this same SQLite snapshot.
    // Older schemas can continue using the ordinary CLI path.
    const starts = []
    let lookup
    for (const run of runs.values()) {
      const prior = previous?.get(run.thread_id)
      if (!previous || (prior?.run_id === run.run_id && prior.status === 'running') ||
          run.status !== 'running' || run.pending || run.completed_at ||
          !(date(run.started) >= now - 15 && date(run.started) <= now + 1)) continue
      const project = projects.find((p) => p.project_id === run.project_id)
      if (!project) continue
      try {
        lookup ??= db.prepare(`SELECT title FROM orchestration_v2_projection_threads
          WHERE thread_id=? AND json_type(payload_json,'$.lineage')='object'
          AND coalesce(json_extract(payload_json,'$.lineage.relationshipToParent'),'') IN ('','fork')`)
        const thread = lookup.get(run.thread_id)
        if (thread) starts.push(t3Row({ threadId: run.thread_id, latestRunId: run.run_id,
          status: 'running', title: thread.title }, project.title, run))
      } catch { break }
    }
    return { projects, runs, native, byProject, starts }
  })
}
export function select(rows, native, now) {
  const seen = new Map()
  for (const r of rows) {
    if (
      !r ||
      !phases.includes(r.phase) ||
      typeof r.key !== 'string' ||
      !r.key ||
      r.key.length > 1024 ||
      (r.source !== 'T3 Code' && native.has(r.key)) ||
      !Number.isFinite(r.updated) ||
      r.updated > now + 60 ||
      now - r.updated > (active(r.phase) ? 21600 : 900)
    )
      continue
    const id = r.source + '/' + r.key
    if ((seen.get(id)?.updated ?? -Infinity) > r.updated) continue
    seen.set(id, {
      ...r,
      started: r.started >= 0 && r.started <= now + 60 ? r.started : undefined,
      name: clip(r.name, 138),
      project: clip(r.project, 68),
    })
  }
  return [...seen.values()]
    .sort(
      (a, b) =>
        phases.indexOf(a.phase) - phases.indexOf(b.phase) ||
        b.updated - a.updated ||
        a.key.localeCompare(b.key),
    )
    .slice(0, 100)
}
export function claudeRows(items, previous, now) {
  const next = new Map([...previous].filter(([, r]) => !active(r.phase) && now - r.updated <= 900))
  for (const t of items) {
    const key = t.sessionId || t.id || (t.pid ? 'pid-' + t.pid : null)
    if (!key) continue
    const phase =
      t.state === 'blocked' || t.status === 'waiting'
        ? 'Needs input'
        : t.state === 'working' || t.status === 'busy'
          ? 'Running'
          : t.state === 'stopped'
            ? 'Stopped'
            : t.state === 'failed'
              ? 'Failed'
              : t.state === 'done' || t.status === 'idle'
                ? 'Completed'
                : null
    if (!phase || (!active(phase) && !active(previous.get(key)?.phase))) continue
    next.set(key, {
      key,
      source: 'Claude Code',
      phase,
      updated: now,
      name: t.name || 'Session ' + key.slice(0, 8),
      project: basename(t.cwd || '') || 'Local project',
    })
  }
  return next
}

// Desktop-managed SSH starts a versioned runtime without installing a CLI
// shim or modifying PATH. Use only the active server's matching release.
export function t3Runtime(home, root) {
  const executable = process.platform === 'win32' ? 't3.exe' : 't3'
  const standard = join(home, '.t3')
  try {
    const runtime = JSON.parse(readFileSync(join(root, 'userdata', 'server-runtime.json'), 'utf8'))
    const version = runtime.serverVersion
    if (typeof version === 'string' && /^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][a-zA-Z0-9.+-]+)?$/.test(version)) {
      for (const base of new Set([root, standard])) {
        const dir = join(base, 'runtime', 'versions', version)
        const file = join(dir, executable)
        try {
          if (readFileSync(join(dir, '.install-complete'), 'utf8').trim() !== version) continue
          accessSync(file, constants.X_OK)
          return { file, type: 'versioned runtime' }
        } catch { /* Not installed here. */ }
      }
    }
  } catch { /* No active runtime metadata. Try the normal CLI. */ }
  for (const base of new Set([root, standard])) {
    const file = join(base, 'bin', executable)
    if (existsSync(file)) return { file, type: 'installed CLI' }
  }
  return { file: executable, type: 'PATH' }
}

export function reader(home = homedir(), root = process.env.T3CODE_HOME ? resolve(process.env.T3CODE_HOME) : join(home, '.t3')) {
  let claude = new Map()
  const cache = new Map()
  const binary = (name, path) => {
    const exe = process.platform === 'win32' ? name + '.exe' : name
    const file = join(home, path, exe)
    return existsSync(file) ? file : exe
  }
  const list = async (file, args, env = {}) =>
    JSON.parse(
      (
        await exec(file, args, {
          cwd: home,
          timeout: 5000,
          windowsHide: true,
          env: { ...process.env, ...env, DISABLE_TELEMETRY: '1', CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1' },
          maxBuffer: 8388608,
        })
      ).stdout,
    )
  let hooks = [], previousRuns, native = new Set(), t3Status, t3Available, t3 = [], codex, claudeAvailable = false
  const db = join(root, 'userdata', 'statev2.sqlite')
  async function readT3(now, onStarts) {
    native = new Set()
    const prior = t3
    t3 = []
    t3Available = undefined
    try {
      const index = projection(db, previousRuns, now)
      previousRuns = index.runs
      const runtime = t3Runtime(home, root)
      native = index.native
      if (onStarts && index.starts.length) {
        const latest = new Map(prior.map((row) => [row.key, row]))
        for (const row of index.starts) {
          const old = latest.get(row.key)
          if (old && old.updated >= row.updated) continue
          latest.set(row.key, { ...row, t3Environment: old?.t3Environment })
        }
        onStarts(select([...latest.values(), ...claude.values(), ...(codex ?? []), ...hooks], native, now))
      }
      let failed = 0, reason = ''
      const live = new Set(index.projects.map((p) => p.project_id))
      for (const id of cache.keys()) if (!live.has(id)) cache.delete(id)
      for (const p of index.projects) {
        try {
          const id = p.project_id,
            signature = JSON.stringify([runtime.file, p.title, index.byProject.get(id)])
          let entry = cache.get(id)
          if (!entry || entry.signature !== signature || entry.expires <= now) {
            const items = await list(runtime.file, ['thread', 'list', '--project', id, '--json'], { T3CODE_HOME: root })
            // Cache only normalized status records. Raw CLI objects can contain extra fields.
            const result = items.map((t) => t3Row(t, p.title, index.runs.get(t.threadId))).filter(Boolean)
            entry = {
              signature,
              rows: result,
              expires: now + (result.some((r) => active(r.phase)) ? 20 : 180),
            }
            cache.set(id, entry)
          }
          t3.push(...entry.rows)
        } catch (error) {
          reason = error.code === 'ENOENT' ? 'CLI not found' : error.code === 'EACCES' ? 'CLI not executable'
            : error.killed ? 'thread list timed out' : 'thread list unavailable'
          cache.delete(p.project_id)
          failed++
        }
      }
      const total = index.projects.length
      if (failed < total) t3Available = failed ? 'T3 Code (partial)' : 'T3 Code'
      t3Status = total === 0 ? 'no active projects in index'
        : runtime.type + ' · ' + (total - failed) + '/' + total + ' projects read' + (failed ? ' · ' + reason : '')
    } catch {
      t3Status = existsSync(db) ? 'index unreadable or unsupported' : 'index not found for this user'
      cache.clear()
    }
  }
  return async (changed, onStarts) => {
    const now = Date.now() / 1000
    if (!changed || changed.has('hooks')) hooks = hookRows(home, now)
    if (!changed || changed.has('t3')) await readT3(now, onStarts)
    if (!changed || changed.has('claude')) {
      try {
        claude = claudeRows(
          await list(binary('claude', '.local/bin'), ['agents', '--json', '--all']),
          claude,
          now,
        )
        claudeAvailable = true
      } catch {
        claude.clear()
        claudeAvailable = false
      }
    }
    if (!changed || changed.has('codex')) {
      try { codex = codexRows(process.env.CODEX_HOME || join(home, '.codex')) }
      catch { codex = undefined }
    }
    const available = [t3Available, claudeAvailable && 'Claude Code', codex && 'Codex', ...new Set(hooks.map(r => r.source))].filter(Boolean)
    const selected = select([...t3, ...claude.values(), ...(codex ?? []), ...hooks], native, now)
    const count = selected.filter((row) => row.source === 'T3 Code').length
    return { rows: selected, available, t3Status: t3Status + ' · ' + count + ' sessions' }
  }
}
