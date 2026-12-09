import {test,expect} from '@playwright/test'
import AxeBuilder from '@axe-core/playwright'
test('desktop console, source explorer and storefront',async({page})=>{
 await page.goto('/');await expect(page.getByText('Healthy',{exact:true})).toBeVisible();await page.screenshot({path:'evidence/tests/overview.png'})
 expect((await new AxeBuilder({page}).withTags(['wcag2a','wcag2aa']).analyze()).violations.map(v=>v.id)).toEqual([])
 await page.getByRole('link',{name:'Bicep explorer'}).click();await page.getByRole('button',{name:'app-service-plan.bicep'}).click();await expect(page.locator('.code-view')).toContainText('F1')
 await page.goto('/#business');await expect(page.locator('.campaign')).toContainText('Welcome to BranchLaunch');await page.screenshot({path:'evidence/tests/storefront.png'})
 await page.getByLabel('Search collection').fill('chair');await page.getByRole('button',{name:/Arc Task Chair/}).click();await page.getByRole('button',{name:'Request a quote'}).click();await page.getByLabel('Your name').fill('Test Customer');await page.getByLabel('Email address').fill('qa@example.invalid');await page.getByLabel('Project details').fill('Testing the quote workflow.');await page.getByRole('button',{name:'Submit inquiry'}).click();await expect(page.getByRole('status')).toContainText('Inquiry received')
})
test('mobile navigation and guided presentation',async({page})=>{await page.setViewportSize({width:390,height:844});await page.goto('/');expect(await page.evaluate(()=>document.documentElement.scrollWidth)).toBe(390);await page.screenshot({path:'evidence/tests/mobile.png'});await page.getByLabel('Open navigation').click();await page.getByRole('link',{name:'Instructor demo'}).click();await page.getByRole('button',{name:'Start cloud project demonstration'}).click();await page.getByRole('button',{name:'Next step'}).click();await expect(page.getByText('STEP 2 OF 11')).toBeVisible()})
