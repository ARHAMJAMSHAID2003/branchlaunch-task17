import {defineConfig} from '@playwright/test'
import {launchOptions} from './scripts/browser.mjs'
export default defineConfig({testDir:'tests/browser',workers:1,use:{baseURL:'http://127.0.0.1:4187',launchOptions},webServer:{reuseExistingServer:!process.env.CI,command:'node backend/server.mjs',url:'http://127.0.0.1:4187/api/health',env:{PORT:'4187',INQUIRY_DIR:'.runtime/browser-tests'}}})
