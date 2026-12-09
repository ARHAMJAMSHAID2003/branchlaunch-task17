import {existsSync} from 'node:fs'
export const launchOptions=existsSync('C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe')?{channel:'msedge'}:{}
