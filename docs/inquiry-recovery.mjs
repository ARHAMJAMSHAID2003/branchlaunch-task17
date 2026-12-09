import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { once } from 'node:events'
import { constants } from 'node:fs'
import { copyFile, mkdir, mkdtemp, readFile, readdir, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { createApp } from '../backend/app.mjs'

// This drill uses a new private directory and synthetic records for every run.
const run = await mkdtemp(path.join(tmpdir(), 'branchlaunch-recovery-'))
const source = path.join(run, 'source')
const backup = path.join(run, 'backup')
const restore = path.join(run, 'restore')
await Promise.all([mkdir(backup), mkdir(restore)])

const application = createApp({ env: { INQUIRY_DIR: source, BRANCH_NAME: 'Recovery drill' } })
const listener = application.listen(0, '127.0.0.1')
const references = []
try {
  await once(listener, 'listening')
  const origin = `http://127.0.0.1:${listener.address().port}`
  const catalog = await (await fetch(`${origin}/api/catalog`)).json()
  assert.ok(catalog.length >= 2)
  for (const product of catalog.slice(0, 2)) {
    const response = await fetch(`${origin}/api/inquiries`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        name: 'Synthetic recovery customer',
        email: 'recovery@example.invalid',
        product: product.id,
        message: 'Fictional inquiry for an isolated recovery exercise.',
      }),
    })
    assert.equal(response.status, 201)
    references.push((await response.json()).reference)
  }
} finally {
  await new Promise((resolve, reject) => listener.close(error => error ? reject(error) : resolve()))
}

const digest = bytes => createHash('sha256').update(bytes).digest('hex')
const names = (await readdir(source)).sort()
assert.deepEqual(names, references.map(reference => reference + '.json').sort())
const manifest = []
for (const name of names) {
  const original = await readFile(path.join(source, name))
  const backupPath = path.join(backup, name)
  await copyFile(path.join(source, name), backupPath, constants.COPYFILE_EXCL)
  const sha256 = digest(original)
  assert.equal(digest(await readFile(backupPath)), sha256)
  manifest.push({ name, sha256 })
}
const manifestPath = path.join(run, 'backup-manifest.json')
await writeFile(manifestPath, JSON.stringify(manifest, null, 2), { flag: 'wx' })

// Recover from the saved backup and manifest without reading the source directory.
const saved = JSON.parse(await readFile(manifestPath, 'utf8'))
for (const entry of saved) {
  const restoredPath = path.join(restore, entry.name)
  await copyFile(path.join(backup, entry.name), restoredPath, constants.COPYFILE_EXCL)
  const bytes = await readFile(restoredPath)
  assert.equal(digest(bytes), entry.sha256)
  assert.equal(JSON.parse(bytes.toString('utf8')).id + '.json', entry.name)
}
assert.deepEqual((await readdir(restore)).sort(), names)
console.log(JSON.stringify({
  operation: 'isolated local inquiry backup and recovery',
  observedUtc: new Date().toISOString(),
  createdViaApi: references.length,
  backedUp: manifest.length,
  restoredAndHashVerified: saved.length,
  syntheticRunDirectory: run,
}, null, 2))
