const {chromium,devices} = require(process.env.DROP_PLAYWRIGHT_MODULE || 'playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');

const origin = 'http://localhost:3000';
const types = {'.html':'text/html','.js':'text/javascript','.css':'text/css','.webp':'image/webp','.png':'image/png'};
const viewports = [
 {name:'desktop',viewport:{width:1440,height:950}},
 {name:'mobile',...devices['iPhone 13']},
 {name:'mobile 320 px',viewport:{width:320,height:780},isMobile:true,hasTouch:true}
];

(async ()=>{
 const browser = await chromium.launch({executablePath:process.env.DROP_CHROMIUM_PATH,args:['--no-sandbox']});
 try {
  for (const {name,...viewport} of viewports) {
   const page = await browser.newPage({...viewport,reducedMotion:'reduce'});
   const errors = [], writes = [];
   page.on('pageerror',error=>errors.push(error.message));
   await page.route('**/*',async route=>{
    const url = new URL(route.request().url());
    if (url.origin!==origin) return route.abort();
    if (route.request().method()!=='GET') {
     writes.push(url.pathname);
     return route.fulfill({status:405});
    }
    const filename = path.join('.',url.pathname==='/' ? 'index.html' : url.pathname);
    const data = await fs.readFile(filename).catch(()=>null);
    if (!data) return route.fulfill({status:404});
    return route.fulfill({body:data,contentType:types[path.extname(filename)] || 'application/octet-stream'});
   });
   await page.goto(origin);
   if (await page.locator('#cp-consent').isVisible()) await page.locator('#cp-consent-none').click();
   await page.locator('.cp-offer-layout').waitFor();
   assert.ok(await page.evaluate(()=>document.getElementById('jak-dziala').nextElementSibling.id==='oferta'));
   assert.equal(await page.locator('[data-offer-bundle=Plus]').getAttribute('aria-pressed'),'true');
   assert.match(await page.locator('#cp-offer-difference').textContent(),/50\s*zł.*Basic/);
   assert.equal(await page.locator('.cp-bundle-grid').isVisible(),false);
   await page.locator('[data-offer-bundle=Basic]').click();
   assert.match(await page.locator('#cp-offer-price').textContent(),/199/);
   assert.equal(await page.locator('#cp-offer-includes .cp-offer-added-part').count(),0);
   await page.locator('[data-offer-bundle=Premium]').press('Enter');
   assert.equal(await page.locator('[data-offer-bundle=Premium]').getAttribute('aria-pressed'),'true');
   assert.match(await page.locator('#cp-offer-includes .cp-offer-added-part').textContent(),/delikatnych powierzchni/);
   assert.match(await page.locator('#cp-bar-price').textContent(),/299/);
   assert.match(await page.locator('#cp-offer-photo').getAttribute('src'),/package_set/);
   await page.locator('[data-offer-view=use]').click();
   assert.match(await page.locator('#cp-offer-photo').getAttribute('src'),/cleaning_demo/);
   await page.locator('.cp-offer-compare summary').click();
   assert.equal(await page.locator('.cp-offer-compare [data-current=true]').count(),7);
   assert.ok(await page.locator('.cp-offer-policy a[href="zwroty-i-reklamacje.html"]').isVisible());
   assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth+1));

   await page.locator('#cp-offer-add').click();
   assert.equal(await page.locator('#cp-cart').isVisible(),false);
   assert.match(await page.locator('#cp-offer-feedback').textContent(),/Dodano CleanPro Premium/);
   await page.locator('.cp-offer-cart-link').click();
   await page.locator('#cp-cart').waitFor();
   assert.match(await page.locator('#cp-cart-items').textContent(),/CleanPro Premium/);
   assert.match(await page.locator('#cp-cart-total').textContent(),/299,00/);
   await page.locator('#cp-checkout-start').click();
   await page.locator('#cp-checkout').waitFor();
   assert.match(await page.locator('#co-items').textContent(),/CleanPro Premium/);
   await page.locator('input[name=delivery][value=courier]').check();
   await page.locator('input[name=payment][value=cod]').check();
   assert.match(await page.locator('#co-total').textContent(),/318,99/);
   await page.reload();
   await page.locator('.cp-offer-cart-link').click();
   assert.match(await page.locator('#cp-cart-items').textContent(),/CleanPro Premium/);
   assert.deepEqual(errors,[]);
   assert.deepEqual(writes,[]);
   console.log(name+' passed');
   await page.close();
  }
 } finally {
  await browser.close();
 }
})().catch(error=>{console.error(error);process.exitCode=1;});
