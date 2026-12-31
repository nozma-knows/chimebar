import { chmodSync, existsSync, lstatSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { randomUUID } from 'node:crypto'

const marker = '# >>> AgentPulse workspace startup >>>'
const header = '#!/bin/bash\n# AgentPulse workspace launcher v1\n'
const quote = (path) => "'" + path.replaceAll("'", "'\\''") + "'"

// A Coder container can be recreated without rebooting its host. Include PID 1's
// start tick so a persisted home (including an orphan socket) works in both cases.
export function workspace() {
  const boot = readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim()
  const init = readFileSync('/proc/1/stat', 'utf8').split(') ').at(-1).split(' ')[19]
  if (!boot || !/^\d+$/.test(init)) throw Error('Cannot identify the current Linux workspace.')
  return boot + '-' + init
}

function launcher(script, node) {
  return header + `set -eu
dir="$HOME/.agentpulse"
[[ -r "$dir/collector.json" ]] || exit 0
# Fast path on subsequent shells. Do not start Node again or undo a manual stop.
if [[ -r "$dir/startup-state" ]]; then
  read -r boot < /proc/sys/kernel/random/boot_id
  read -r stat < /proc/1/stat
  read -ra fields <<< "\${stat##*) }"
  read -r previous action < "$dir/startup-state" || :
  if [[ "$previous" == "$boot-\${fields[19]}" && ( "$action" == paused || -S "$dir/collector.sock" ) ]]; then
    exit 0
  fi
fi
node=${quote(node)}
if [[ -x "$node" ]]; then
  export PATH="\${node%/*}:$PATH"
else
  node=node
fi
cd "$HOME"
exec "$node" ${quote(script)} boot "$1"
`
}

function block(source) {
  return `${marker}
if [ -x "$HOME/.agentpulse/startup.sh" ]; then
  "$HOME/.agentpulse/startup.sh" ${source} </dev/null >/dev/null 2>&1 || :
fi
# <<< AgentPulse workspace startup <<<
`
}

function file(path) {
  const stat = lstatSync(path, { throwIfNoEntry: false })
  if (!stat) return null
  if (!stat.isFile() || stat.uid !== process.getuid() || stat.nlink !== 1 || stat.mode & 0o022)
    throw Error('Unsafe or linked file: ' + path)
  const text = readFileSync(path, 'utf8')
  if (text.includes('\uFFFD') || text.includes('\0')) throw Error('Not a text file: ' + path)
  return { text, mode: stat.mode & 0o777 }
}

function replace(path, text, mode) {
  const tmp = path + '.' + randomUUID()
  writeFileSync(tmp, text, { mode: 0o600, flag: 'wx' })
  try {
    chmodSync(tmp, mode)
    renameSync(tmp, path)
  } finally {
    if (existsSync(tmp)) unlinkSync(tmp)
  }
}

export function startup(home, current = workspace) {
  const dir = join(home, '.agentpulse')
  const helper = join(dir, 'startup.sh')
  const state = join(dir, 'startup-state')
  const hooks = [
    ['personalize', 'coder', '#!/bin/bash\n'],
    ['.bashrc', 'bash', ''],
  ]

  // Track files created by us inside the marked block so removal can distinguish
  // a new file from an existing empty one. Leave all user text outside it intact.
  function edit(name, source, prefix, enable) {
    const path = join(home, name)
    const old = file(path)
    const text = old?.text ?? prefix
    const section = block(source)
    const created = section.replace(marker, marker + ' (new file)')
    if (text.includes(marker)) {
      const exact = text.includes(created) ? created : section
      if (!text.includes(exact) || text.split(marker).length !== 2)
        throw Error('Edited AgentPulse block in ' + name + '. Left untouched.')
      if (!enable) {
        const rest = text.replace(exact, '')
        if (exact === created && rest === prefix) unlinkSync(path)
        else replace(path, rest, old.mode)
      }
    } else if (enable) {
      if (source === 'coder' && old && (!(old.mode & 0o100) ||
          !/^#![ \t]*(?:\/bin\/|\/usr\/bin\/(?:env[ \t]+)?)(?:ba)?sh[ \t]*\n/.test(text)))
        throw Error('Existing personalize is not an executable Bash or sh script. Left untouched.')
      const index = text.startsWith('#!') ? text.indexOf('\n') + 1 : 0
      if (text.startsWith('#!') && !index) throw Error('Incomplete shebang in ' + name)
      replace(path, text.slice(0, index) + (old ? section : created) + text.slice(index),
        old?.mode ?? (source === 'coder' ? 0o700 : 0o600))
    }
  }

  function configure(enable, script, node = process.execPath) {
    const existing = file(helper)
    if (existing && !existing.text.startsWith(header)) throw Error('Unrecognized startup.sh. Left untouched.')
    if (enable) {
      current()
      file(state)
      if (!existing && existsSync(state)) throw Error('Unexpected startup-state. Left untouched.')
    } else if (existing) {
      unlinkSync(helper)
      if (existsSync(state)) unlinkSync(state)
    }
    const installed = [], warnings = []
    for (const [name, source, prefix] of hooks) {
      try {
        edit(name, source, prefix, enable)
        installed.push(name)
      } catch (error) {
        warnings.push(error.message)
      }
    }
    if (enable) {
      if (!installed.length) throw Error(warnings.join('\n'))
      replace(helper, launcher(script, node), 0o700)
    }
    return { installed, warnings }
  }

  function record(action) {
    if (file(helper)?.text.startsWith(header)) replace(state, current() + ' ' + action + '\n', 0o600)
  }
  function status() {
    if (!file(helper)?.text.startsWith(header)) return 'Autostart off.'
    const [id, action] = (file(state)?.text ?? '').trim().split(' ')
    const reason = { coder: 'Coder startup', bash: 'Bash fallback', manual: 'manual start', paused: 'paused until next workspace start' }
    return 'Autostart enabled · ' + (id === current() ? reason[action] ?? 'unverified' : 'waiting for startup')
  }
  return { configure, record, status }
}
