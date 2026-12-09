import {chromium,expect} from '@playwright/test'
import {launchOptions} from './browser.mjs'
const [url,campaign,file]=process.argv.slice(2)
const browser=await chromium.launch(launchOptions)
try{const page=await browser.newPage();await page.goto(url+'/#business');await expect(page.locator('.campaign b')).toHaveText(campaign);await page.screenshot({path:file});console.log('Rendered storefront campaign verified.')}finally{await browser.close()}
