import {useState,type ReactNode} from 'react'
import {Box,Braces,Cloud,Code2,Layers3,Network,PanelTop,Store,ChevronRight,CheckCircle2,Clock3} from 'lucide-react'
import {nodes,stamp,type Event} from './model'
export const glyphs=[Braces,Cloud,Box,Layers3,PanelTop,Store]
export function Badge({children,tone='slate'}:{children:ReactNode;tone?:string}){return <span className={'badge '+tone}>{children}</span>}
export function Card({title,aside,children,icon}:{title:string;aside?:ReactNode;children:ReactNode;icon?:ReactNode}){return <section className="card"><div className="card-head"><h2>{icon}{title}</h2>{aside}</div>{children}</section>}
export function Rows({items}:{items:[string,ReactNode][]}){return <dl className="rows">{items.map(([k,v])=><div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}</dl>}
export function Topology({full=false}:{full?:boolean}){
  const [active,set]=useState(2)
  const indices=full?[0,1,2,3,4,5]:[0,2,3,4]
  return <Card title="Resource topology" icon={<Network size={19}/>} aside={<Badge tone="blue">Template design</Badge>}>
    <div className={'topology '+(full?'full':'')}>{indices.map((idx,i)=>{const Icon=glyphs[idx];return <div className="node-wrap" key={idx}><button className={'node '+(idx===active?'selected':'')} onClick={()=>set(idx)} aria-pressed={idx===active}><span className={'node-glyph n'+idx}><Icon size={23}/></span><b>{nodes[idx].name}</b></button>{i<indices.length-1&&<ChevronRight className="edge" size={16}/>}</div>})}</div>
    <div className="node-detail"><div><span className="dot blue-dot"/><b>{nodes[active].name}</b><code>{nodes[active].type}</code></div><p>{nodes[active].detail}</p>{full&&<small>Definition · {nodes[active].module}</small>}</div></Card>
}
export function EventList({events}:{events:Event[]}){
  if(!events.length)return <div className="empty"><Clock3 size={24}/><div><b>Awaiting Azure evidence</b><p>Validated deployment runs appear here after the CLI records them.</p></div></div>
  return <div className="records">{events.slice().reverse().map((e,i)=><details key={e.at+i}><summary><CheckCircle2 size={16}/><b>{e.stage}</b><span>{stamp(e.at)}</span></summary><p>{e.summary}</p><code>{e.command}</code><Rows items={[['Run',e.run],['Deployment',e.deployment || 'Pre-deployment'],['Elapsed',e.seconds+' s']]}/><pre>{JSON.stringify(e.facts,null,2)}</pre></details>)}</div>
}
export function Code({source}:{source:string}){return <div className="code-view"><div><Code2 size={15}/> BICEP</div><pre>{source.split('\n').map((line,i)=><span className="line" key={i}><i>{i+1}</i><span>{line.split(/('[^']*'|\b(?:resource|module|param|output|var|targetScope|true|false|scope|properties)\b)/g).map((s,j)=><span className={s.startsWith("'")?'str':/^(resource|module|param|output|var|targetScope|true|false|scope|properties)$/.test(s)?'kw':''} key={j}>{s}</span>)}</span></span>)}</pre></div>}
