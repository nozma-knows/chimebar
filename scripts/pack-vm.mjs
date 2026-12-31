// Run in the isolated npm ci staging directory. Ship only the runtime, its
// documentation and dependencies. No local state, hostnames or install hooks.
import { readdirSync, readFileSync, writeFileSync, copyFileSync } from 'node:fs'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { createHash } from 'node:crypto'

const out = process.argv[2]
const files = {}
function collect(folder) {
  for (const entry of readdirSync(folder, { withFileTypes: true })) {
    const path = join(folder, entry.name)
    if (entry.name.startsWith('.') || path === 'test.mjs') continue
    if (entry.isDirectory()) collect(path)
    else if (entry.isFile()) files[path] = readFileSync(path).toString('base64')
    else throw Error('Unexpected package entry')
  }
}
collect('.')
const archive = gzipSync(JSON.stringify(files))
const { version } = JSON.parse(readFileSync('package.json'))
const hash = createHash('sha256').update(archive).digest('hex')
writeFileSync(join(out, 'Collector.gz'), archive)
writeFileSync(join(out, 'Collector.json'), JSON.stringify({ version, hash }))
copyFileSync(new URL('../Resources/CollectorManager.mjs', import.meta.url), join(out, 'CollectorManager.mjs'))
