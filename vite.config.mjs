import { defineConfig } from 'vite'
export default defineConfig({root:'frontend',server:{port:5173,strictPort:true,proxy:{'/api':'http://127.0.0.1:4173'},fs:{allow:[process.cwd()]}},build:{outDir:'../dist',emptyOutDir:true}})
