import {useCallback,useEffect,useState} from 'react'
import main from '../../infra/main.bicep?raw'
import plan from '../../infra/modules/app-service-plan.bicep?raw'
import app from '../../infra/modules/web-app.bicep?raw'
import dev from '../../infra/parameters/dev.json'
import opening from '../../infra/parameters/dev.opening.json'
import staging from '../../infra/parameters/staging.json'
import prod from '../../infra/parameters/prod.json'
export const templates={'main.bicep':main,'app-service-plan.bicep':plan,'web-app.bicep':app}
export const profiles={dev,staging,prod}
export const base=dev.parameters
export const changed=opening.parameters
export type Config={business:string;branch:string;campaign:string;announcement:string;environment:string;version:string;hosting:string;storage:string;contact:string;hours:string;address:string}
export type Product={id:string;name:string;description:string;material:string;category:string;image:string}
export type Facts={tier?:string;region?:string;count?:number;url?:string;tags?:Record<string,string>;before?:string;after?:string;campaign?:string;group?:string;plan?:string;app?:string;branch?:string;changes?:{type:string;name:string}[]}
export type Event={stage:string;command:string;summary:string;at:string;run:string;deployment:string|null;seconds:number;facts:Facts}
export type Probe={time:string;ms:number;up:boolean}
export type Health={started:string;checkedAt:string;status:string;requests:number;errors:number}
export function useResource<T>(url:string){
  const [data,setData]=useState<T>();const [error,setError]=useState('');const [revision,reload]=useState(0)
  useEffect(()=>{const ctrl=new AbortController();setError('')
    fetch(url,{signal:ctrl.signal}).then(async r=>{if(!r.ok)throw Error();return r.json()}).then(setData).catch(()=>{if(!ctrl.signal.aborted)setError('Could not load '+url+'. Check the backend connection.')})
    return ()=>ctrl.abort()
  },[url,revision])
  return {data,error,refresh:useCallback(()=>reload(n=>n+1),[])}
}
export function useProbes(){
  const [samples,setSamples]=useState<Probe[]>([]),[health,setHealth]=useState<Health>()
  useEffect(()=>{let active=true;let pending=false
    const probe=async()=>{if(pending)return;pending=true;const start=performance.now();let up=false
      try{const r=await fetch('/api/health',{cache:'no-store',signal:AbortSignal.timeout(8000)});if(!r.ok)throw Error();const h=await r.json();up=h.status==='ok';if(active)setHealth(h)}catch{}finally{pending=false}
      if(active)setSamples(prev=>[...prev.slice(-29),{time:new Date().toLocaleTimeString(),ms:Math.round(performance.now()-start),up}])
    };void probe();const id=setInterval(probe,10000);return()=>{active=false;clearInterval(id)}
  },[])
  return {samples,health}
}
export const stamp=(s:string)=>new Date(s).toLocaleString()
export const nodes=[
  {name:'Bicep source',type:'Infrastructure as code',module:'infra/main.bicep',detail:'The subscription entry point describes the group, parameters and module references.'},
  {name:'Resource Manager',type:'Azure control plane',module:'Subscription deployment',detail:'ARM evaluates dependencies, previews changes and records the deployment.'},
  {name:'Resource group',type:'Microsoft.Resources/resourceGroups',module:'main.bicep',detail:'The dedicated group scopes ownership, inventory and approved teardown.'},
  {name:'App Service plan',type:'Microsoft.Web/serverfarms',module:'app-service-plan.bicep',detail:'A Free F1 Linux plan supplies shared compute for the web application.'},
  {name:'Web application',type:'Microsoft.Web/sites',module:'web-app.bicep',detail:'The site consumes the plan ID and applies branch identity, campaign settings and HTTPS.'},
  {name:'Branch storefront',type:'React + Express',module:'scripts/package.mjs',detail:'A separate ZIP supplies the application. Its public configuration API reads the deployed app settings.'}]
