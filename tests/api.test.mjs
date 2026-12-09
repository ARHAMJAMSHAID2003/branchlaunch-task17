import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtemp,readFile,rm} from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import {createApp} from '../backend/app.mjs'
const valid={name:'Test',email:'test@example.invalid',product:'chair',message:'Testing a chair inquiry.'}
async function run(env,fn){const s=createApp({env}).listen(0,'127.0.0.1');await new Promise(r=>s.once('listening',r));const base='http://127.0.0.1:'+s.address().port;try{await fn((p,body)=>fetch(base+p,body?{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}:{}))}finally{s.closeAllConnections();await new Promise(r=>s.close(r))}}
test('dynamic branch, campaign, catalog and health',()=>run({CAMPAIGN_TITLE:'Opening',AVAILABLE_PRODUCTS:'desk'},async req=>{assert.equal((await(await req('/api/config')).json()).campaign,'Opening');assert.deepEqual((await(await req('/api/catalog')).json()).map(x=>x.id),['desk']);assert.equal((await(await req('/api/health')).json()).status,'ok')}))
test('inquiry persisted privately, invalid input rejected',async()=>{const dir=await mkdtemp(path.join(os.tmpdir(),'branchlaunch-'));try{await run({INQUIRY_DIR:dir},async req=>{assert.equal((await req('/api/inquiries',{})).status,400);const res=await req('/api/inquiries',valid);assert.equal(res.status,201);const id=(await res.json()).reference;assert.equal(JSON.parse(await readFile(path.join(dir,id+'.json'))).email,valid.email);assert.equal((await req('/api/inquiries')).status,404)})}finally{await rm(dir,{recursive:true})}})
test('Azure without durable storage rejects submission',()=>run({WEBSITE_SITE_NAME:'test'},async req=>assert.equal((await req('/api/inquiries',valid)).status,503)))
