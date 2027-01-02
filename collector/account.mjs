import { isHook } from './hooks.mjs'
import {
  createHash,
  randomBytes,
  randomUUID,
  generateKeyPairSync,
  createPublicKey,
  diffieHellman,
  hkdfSync,
  createCipheriv,
  createDecipheriv,
} from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'

export const origin = 'https://agentpulse-accounts.nozma-knows.workers.dev'
const beta = 'https://agentpulse-accounts.nozma-knows.workers.dev'
const valid = (s) => typeof s === 'string' && /^[A-Za-z0-9_-]{43}$/.test(s)
const hash = (text) => createHash('sha256').update(text).digest()
const random = () => randomBytes(32).toString('base64url')

export function login() {
  const verifier = random(),
    token = random()
  const { privateKey, publicKey } = generateKeyPairSync('x25519')
  const key = publicKey.export({ format: 'jwk' }).x
  const id = hash(token).toString('base64url')
  const fp = hash(id + '.' + key)
    .toString('hex')
    .slice(0, 8)
    .toUpperCase()
  return {
    verifier,
    token,
    privateKey,
    key,
    id,
    fingerprint: fp.slice(0, 4) + ' ' + fp.slice(4),
    challenge: hash(verifier).toString('base64url'),
  }
}

export function api(config, base) {
  // Collectors before 0.4.2 only had beta credentials.
  const issuedBy = config.issuedBy ?? beta
  if (issuedBy !== beta && issuedBy !== origin) throw Error('Unknown account service.')
  base ??= issuedBy
  if (
    !valid(config.account) ||
    !valid(config.token) ||
    (base !== issuedBy && !/^http:\/\/127\.0\.0\.1:\d+$/.test(base))
  )
    throw Error('Invalid account settings.')
  const url = base + '/v2/' + config.account + '/'
  return {
    endpoint: url.replace(/^http/, 'ws') + 'sync',
    async post(route, data = {}) {
      const res = await fetch(url + route, {
        method: 'POST',
        redirect: 'error',
        signal: AbortSignal.timeout(12000),
        headers: { Authorization: 'Bearer ' + config.token, 'Content-Type': 'application/json' },
        body: JSON.stringify(data),
      })
      if (!res.ok)
        throw Error('Account request failed (' + res.status + '). Check account approval or sign in again.')
      return res.json()
    },
  }
}

function unwrap(attempt, account, text) {
  const data = Buffer.from(text, 'base64')
  if (data.length !== 92) throw Error('Invalid device approval.')
  const peer = createPublicKey({
    format: 'jwk',
    key: { kty: 'OKP', crv: 'X25519', x: data.subarray(0, 32).toString('base64url') },
  })
  const shared = diffieHellman({ privateKey: attempt.privateKey, publicKey: peer })
  const wrapping = hkdfSync(
    'sha256',
    shared,
    Buffer.from(account),
    Buffer.from('AgentPulse device approval v2/' + attempt.id),
    32,
  )
  const cipher = createDecipheriv('aes-256-gcm', Buffer.from(wrapping), data.subarray(32, 44))
  cipher.setAuthTag(data.subarray(-16))
  return Buffer.concat([cipher.update(data.subarray(44, -16)), cipher.final()]).toString('base64')
}

export async function enroll(attempt, answer, name, waiting, base = origin) {
  const [account, code, ...extra] = answer.trim().split('.')
  if (!valid(account) || !valid(code) || extra.length)
    throw Error('Paste the complete one-time code from Chimebar.')
  const config = { account, token: attempt.token, device: randomUUID(), name, issuedBy: origin }
  const client = api(config, base)
  const initial = await client.post('enroll', {
    code,
    verifier: attempt.verifier,
    publicKey: attempt.key,
    name,
    collector: true,
  })
  try {
    if (initial.state !== 'pending') throw Error('Sign in on a Mac first.')
    await waiting(attempt.fingerprint)
    const limit = Date.now() + 600000
    while (Date.now() < limit) {
      const result = await client.post('status')
      if (result.state === 'approved') return { ...config, key: unwrap(attempt, account, result.envelope) }
      await sleep(3000)
    }
    throw Error('Approval timed out.')
  } catch (e) {
    await client.post('remove', { id: attempt.id }).catch(() => {})
    throw e
  }
}

export function remove(config) {
  return api(config).post('remove', { id: hash(config.token).toString('base64url') })
}

export function seal(config, sessions) {
  // Earlier clients reject unknown enum values in rows. They ignore extraRows.
  const rows = sessions.filter(row => !isHook(row))
  const extraRows = sessions.filter(isHook)
  const nonce = randomBytes(12)
  const cipher = createCipheriv('aes-256-gcm', Buffer.from(config.key, 'base64'), nonce)
  const record = { version: 1, device: config.device, name: config.name, time: Date.now() / 1000, rows }
  if (extraRows.length) record.extraRows = extraRows
  const payload = Buffer.from(JSON.stringify(record))
  if (payload.length > 131072 - 28) throw Error('Snapshot too large')
  return Buffer.concat([nonce, cipher.update(payload), cipher.final(), cipher.getAuthTag()])
}
