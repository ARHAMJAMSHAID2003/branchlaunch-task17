import express from 'express'
import { randomUUID } from 'node:crypto'
import { mkdir, writeFile, readFile } from 'node:fs/promises'
import path from 'node:path'
import catalog from './catalog.json' with { type: 'json' }

function blobContainer(raw) {
  const url = new URL(raw)
  if (url.protocol !== 'https:' || !/^[a-z0-9]{3,24}\.blob\.core\.windows\.net$/.test(url.host) || !/^\/[a-z0-9-]{3,63}\/?$/.test(url.pathname) || url.search || url.hash || url.username || url.password) throw Error('Invalid private container URL')
  return url.href.replace(/\/$/, '')
}
async function saveBlob(env, record, request) {
  const container = blobContainer(env.INQUIRY_BLOB_URL)
  if (!env.IDENTITY_ENDPOINT || !env.IDENTITY_HEADER) throw Error('Identity unavailable')
  const identity = new URL(env.IDENTITY_ENDPOINT)
  identity.searchParams.set('api-version', '2019-08-01')
  identity.searchParams.set('resource', 'https://storage.azure.com/')
  const token = await request(identity, {headers:{'X-IDENTITY-HEADER':env.IDENTITY_HEADER},signal:AbortSignal.timeout(5000)})
  if (!token.ok) throw Error('Identity unavailable')
  const {access_token} = await token.json()
  const result = await request(container + '/' + record.id + '.json', {method:'PUT',headers:{Authorization:'Bearer '+access_token,'x-ms-version':'2023-11-03','x-ms-date':new Date().toUTCString(),'x-ms-blob-type':'BlockBlob','If-None-Match':'*','Content-Type':'application/json'},body:JSON.stringify(record),signal:AbortSignal.timeout(10000)})
  if (result.status !== 201) throw Error('Storage unavailable')
}
export function createApp({env=process.env, root=process.cwd(), request=fetch}={}) {
  const app = express()
  const cloud = Boolean(env.WEBSITE_SITE_NAME || env.WEBSITE_INSTANCE_ID)
  const mode = env.INQUIRY_BLOB_URL ? 'blob' : cloud ? 'disabled' : 'local'
  const ids = (env.AVAILABLE_PRODUCTS || '').split(',').map(s=>s.trim()).filter(Boolean)
  const products = catalog.filter(p=>!ids.length || ids.includes(p.id))
  const config = {business:env.BUSINESS_NAME || 'Fieldwork Studio',branch:env.BRANCH_NAME || 'Karachi Studio',campaign:env.CAMPAIGN_TITLE || 'Welcome to BranchLaunch',announcement:env.CAMPAIGN_ANNOUNCEMENT || 'Explore our collection and book a workspace consultation.',environment:env.APP_ENV || 'dev',version:env.APP_VERSION || '1.0.0',hosting:cloud?'Azure App Service':'Local workspace',storage:mode,contact:env.BRANCH_CONTACT || 'studio@fieldwork.example',hours:env.BRANCH_HOURS || 'Monday–Saturday, 10:00–18:00',address:env.BRANCH_ADDRESS || (env.BRANCH_NAME || 'Karachi Studio') + ' · Design district (fictional)'}
  const started = new Date().toISOString()
  const stats = {requests:0,errors:0}
  app.disable('x-powered-by')
  app.use((req,res,next)=>{
    res.set({'X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer','X-Frame-Options':'DENY','Content-Security-Policy':"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; font-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"})
    if (req.path.startsWith('/api/')) {res.set('Cache-Control','no-store');res.on('finish',()=>{stats.requests++;if(res.statusCode>=500)stats.errors++})}
    next()
  })
  app.use(express.json({limit:'8kb'}))
  app.get('/api/config',(_req,res)=>res.json(config))
  app.get('/api/catalog',(_req,res)=>res.json(products))
  app.get('/api/health',(_req,res)=>res.json({status:'ok',started,checkedAt:new Date().toISOString(),...stats}))
  app.get('/api/evidence', async (_req,res)=>{
    try {
      const file = env.PUBLIC_EVIDENCE_FILE || path.join(root,cloud?'evidence.json':'evidence/public.json')
      const parsed = JSON.parse(await readFile(file,'utf8').then(s=>s.replace(/^\uFEFF/,'')))
      res.json({events:Array.isArray(parsed.events)?parsed.events:[]})
    } catch(e) {if(e.code==='ENOENT')return res.json({events:[]});res.status(503).json({error:'Evidence is unavailable.'})}
  })
  app.post('/api/inquiries',async(req,res)=>{
    if (!req.is('application/json')) return res.status(415).json({error:'Send JSON.'})
    const fields = Object.fromEntries(['name','email','product','message'].map(k=>[k,typeof req.body?.[k]==='string'?req.body[k].trim():'']))
    if (!fields.name || fields.name.length>80 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(fields.email) || fields.email.length>254 || fields.message.length<10 || fields.message.length>1500 || !products.some(p=>p.id===fields.product)) return res.status(400).json({error:'Enter a name, valid email, available product and a message of 10–1500 characters.'})
    if (mode==='disabled') return res.status(503).json({error:'Online inquiry storage is disabled for this branch.'})
    const record = {...fields,id:randomUUID(),branch:config.branch,createdAt:new Date().toISOString(),status:'received'}
    try {
      if (mode==='blob') await saveBlob(env,record,request)
      else {
        const dir = env.INQUIRY_DIR || path.join(root,'.runtime/inquiries')
        await mkdir(dir,{recursive:true})
        await writeFile(path.join(dir,record.id+'.json'),JSON.stringify(record),{flag:'wx',mode:0o600})
      }
      res.status(201).json({reference:record.id})
    } catch {res.status(503).json({error:'Storage is unavailable. Your inquiry could not be confirmed.'})}
  })
  app.use('/api',(_req,res)=>res.status(404).json({error:'Unknown API route.'}))
  app.use(express.static(path.join(root,'dist')))
  app.use((err,_req,res,_next)=>res.status(err.status===413?413:err.status===400?400:500).json({error:err.status===413?'Request too large.':err.status===400?'Invalid JSON.':'Request failed.'}))
  return app
}
