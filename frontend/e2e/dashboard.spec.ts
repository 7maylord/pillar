import {test,expect} from '@playwright/test';
test('settled mandate renders reconciled chain values',async({page})=>{
  await page.goto('/');await page.getByRole('link',{name:'View the reference mandate'}).click();await expect(page.getByRole('heading',{name:'Your liquidity mandate'})).toBeVisible();
  await expect(page.getByText('Settled · Indexed API')).toBeVisible();await expect(page.getByText('0h 50m 0s')).toBeVisible();
  await expect(page.getByText('9,500 USDC',{exact:true})).toBeVisible();await expect(page.getByText('2,000 USDC',{exact:true})).toBeVisible();
  await expect(page.getByText('Final entitlements')).toBeVisible();await expect(page.getByRole('heading',{name:'Qualification intervals and management'})).toBeVisible();await expect(page.getByText('Below target')).toBeVisible();await page.screenshot({path:'docs/dashboard.png',fullPage:true});
});
test('dashboard remains usable on a mobile viewport',async({page})=>{await page.setViewportSize({width:390,height:844});await page.goto('/');await page.getByRole('link',{name:'View the reference mandate'}).click();await expect(page.getByRole('heading',{name:'Vault positions and idle inventory'})).toBeVisible();await expect(page.getByRole('button',{name:'Connect wallet'})).toBeVisible();await expect(page.getByRole('button',{name:'Claim manager recipient'})).toBeVisible();});
