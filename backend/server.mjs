import {createApp} from './app.mjs'
const port=Number(process.env.PORT || 4173)
const host=process.env.WEBSITE_SITE_NAME?'0.0.0.0':'127.0.0.1'
createApp().listen(port,host,()=>console.log('BranchLaunch listening on http://'+host+':'+port))
