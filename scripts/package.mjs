import { build } from 'esbuild'
import { zipSync } from 'fflate'
import {readFile,writeFile,readdir,mkdir} from 'node:fs/promises'
import path from 'node:path'
const {outputFiles:[server]}=await build({entryPoints:['backend/server.mjs'],bundle:true,platform:'node',target:'node24',format:'cjs',write:false})
const files={'server.cjs':server.contents}
async function addTree(dir){
  for(const entry of await readdir(dir,{withFileTypes:true})){
    const filename=path.posix.join(dir,entry.name)
    if(entry.isDirectory()) await addTree(filename)
    else files[filename]=await readFile(filename)
  }
}
await addTree('dist')
try {files['evidence.json']=await readFile('evidence/public.json')} catch(e){if(e.code!=='ENOENT')throw e}
await mkdir('build',{recursive:true})
await writeFile('build/branchlaunch.zip',zipSync(files))
console.log('Built build/branchlaunch.zip with '+Object.keys(files).length+' files.')
