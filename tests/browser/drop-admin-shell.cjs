const { chromium } = require(process.env.DROP_PLAYWRIGHT_MODULE || 'playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');

const origin='http://localhost:3000';
const orderId='c0d0afe4-d9e1-4e1f-ba6c-c81a66a85c83';
const first={id:orderId,store_id:'cleanpro',order_number:'CP-000123',created_at:'2026-12-01',
 total_grosz:25400,payment_status:'pending',fulfillment_status:'processing',checkout_delivery:'courier',
 checkout_payment_method:'cod',shipping_source:'self',shipping_revision:1};
const stores=[{id:'cleanpro',name:'CleanPro'},{id:'gardenpro',name:'GardenPro'}];
const queueNames=['overdue','new','shipping','ready','cases'];
const emptyQueue=queueNames.map(kind=>({kind,total:0,orders:[]}));
const data={
 stores, rows:[first], queue:emptyQueue,
 current:{totals:{ordered:25400,count:1,cash_period:0,product_margin:null,incomplete:1},
  trend:[{week:'2026-11-23',net:10000,contribution:-1000},{week:'2026-11-30',net:18000,contribution:3500}],
  costs:[{kind:'delivery',actual:750,unknown:0,estimate:0}]},
 previous:{totals:{ordered:19000,count:1},trend:[],costs:[]}
};
const config={settings:{revision:1,currency:'PLN',recognition:'receipt',marketing_allocation:'none'},prices:[],audit:[]};
const communication={revision:0,order_prefix:'CP',brand_name:'CleanPro',tagline:'',
 color:'#123e30',accent:'#e6f4ee',automatic:[],images:[]};

async function routes(page,fixture,requests) {
 await page.route('**/*',async route=>{
  const url=new URL(route.request().url()),path=url.pathname, body=route.request().postDataJSON();
  if (url.origin===origin) {
   const content=await fs.readFile('.'+path).catch(()=>null);
   const mime=path.endsWith('.html')?'text/html':path.endsWith('.css')?'text/css':'text/javascript';
   return content ? route.fulfill({body:content,contentType:mime}) : route.fulfill({status:404});
  }
  requests.push({path,body,url});
  let response=[];
  if (path.endsWith('/auth/v1/token')) response={access_token:'fixture.user.token'};
  if (path.endsWith('/drop_is_admin')) response=true;
  if (path.endsWith('/stores')) response=fixture.stores;
  if (path.endsWith('/orders') || path.endsWith('/drop_search_orders')) response=fixture.rows;
  if (path.endsWith('/drop_finance_report')) {
   const order={...first,order_day:'2026-12-01',ordered:25400,receipts:0,refunds:0,gaps:['product_missing']};
   response=body.p_kind==='overview' ? (fixture.date && body.p_to!==fixture.date ? fixture.previous : fixture.current) :
    {total:1,rows:[order]};
  }
  if (path.endsWith('/drop_finance_config')) response=config;
  if (path.endsWith('/drop_shipping_readiness')) response=[];
  if (path.endsWith('/drop_logistics_work_queue')) response=fixture.queue || emptyQueue;
  if (path.endsWith('/drop_communication_settings')) response=communication;
  if (path.endsWith('/drop_order_operations')) response={notes:[],cases:[]};
  if (path.endsWith('/drop_order_logistics')) response={suppliers:[],history:[]};
  if (path.endsWith('/drop_get_delivery_details')) response={name:'Zamówienie testowe',email:'fixture@example.invalid',
   phone:'555555555',street:'Testowa 1',postalCode:'00-001',city:'Miasto'};
  if (path.endsWith('/drop_store_operations')) response={suppliers:[],inventory:[],movements:[],notifications:[]};
  if (path.endsWith('/drop_store_fulfillment_settings')) response={revision:0};
  if (path.endsWith('/drop_save_order_logistics')) response=null;
  return route.fulfill({json:response,headers:{'Access-Control-Allow-Origin':origin}});
 });
}

async function visibleWidth(page, area) {
 const result=await page.evaluate(selector=>{
  const doc=document.documentElement;
  const container=selector && document.querySelector(selector);
  const workspace=document.getElementById('workspace');
  return {page:doc.scrollWidth-doc.clientWidth,main:workspace.scrollWidth-workspace.clientWidth,
   area:container ? container.scrollWidth-container.clientWidth : 0};
 },area);
 assert.ok(result.page<=1 && result.main<=1 && result.area<=1,JSON.stringify(result));
}

async function login(page) {
 await page.goto(origin+'/drop-admin.html');
 await page.locator('#email').fill('tester@example.invalid');
 await page.locator('#password').fill('fixture-secret');
 await page.locator('#submit').click();
 await page.locator('#dashboardHeading').waitFor();
 await page.waitForFunction(()=>document.querySelector('#dashboardKpis').getAttribute('aria-busy')==='false');
}

async function menu(page,key,mobile) {
 if (mobile) await page.locator('#moreNav').click();
 await page.locator('#adminNavigation button[data-route="'+key+'"]').click();
}

async function exercise(browser,width) {
 const mobile=width<=768;
 const page=await browser.newPage({viewport:{width,height:900},isMobile:mobile,hasTouch:mobile,deviceScaleFactor:1});
 page.setDefaultTimeout(7500);
 const requests=[],errors=[];
 page.on('pageerror',error=>errors.push(error.message));
 try {
  await routes(page,data,requests);
  await login(page);
  assert.equal(await page.locator('#dashboardKpis .dash-kpi').count(),4);
  assert.equal(await page.locator('#dashboardKpis .dash-kpi dd').last().textContent(),'—');
  assert.equal(await page.locator('.chart-bar').count(),6);
  assert.equal(await page.locator('.mobile-nav').isVisible(),mobile);
  await visibleWidth(page,'#dashboardPanel');
  const presets=page.locator('#periodPresets');
  const filtered=page.waitForRequest(req=>req.url().endsWith('/drop_finance_report') && req.postDataJSON().p_from===req.postDataJSON().p_to);
  await presets.getByRole('button',{name:'Dzisiaj'}).click();
  await filtered;
  assert.equal(await presets.getByRole('button',{name:'Dzisiaj'}).getAttribute('aria-pressed'),'true');
  await page.locator('#periodCustom summary').click();
  await page.locator('#dashboardFrom').fill('2026-11-14');
  await page.locator('#dashboardTo').fill('2026-11-30');
  await Promise.all([
   page.waitForRequest(req=>req.url().endsWith('/drop_finance_report') && req.postDataJSON().p_from==='2026-11-14'),
   page.locator('#periodForm button').click()
  ]);

  if (mobile) {
   await page.locator('#moreNav').click();
   await page.locator('#activeStore').selectOption('cleanpro');
   assert.equal(await page.locator('#workspace').getAttribute('inert'),'');
   await page.keyboard.press('Escape');
   assert.equal(await page.locator('#sidebarOverlay').isVisible(),false);
   await page.locator('#mobileSearch').click();
  } else await page.locator('#activeStore').selectOption('cleanpro');
  await page.locator('#globalSearchInput').fill('CP-000123');
  await Promise.all([
   page.waitForRequest(req=>req.url().includes('/drop_search_orders') && new URL(req.url()).searchParams.get('p_search')==='CP-000123'),
   page.locator('#globalSearchInput').press('Enter')
  ]);
  await page.locator('#salesHeading').waitFor();
  await page.locator('#rows .badge').first().waitFor();
  const scope=page.waitForRequest(req=>req.url().includes('/drop_search_orders') &&
   new URL(req.url()).searchParams.get('fulfillment_status')==='eq.processing');
  await page.locator('#statusFilter').selectOption('processing');
  await scope;
  await page.locator('#rows').getByRole('button',{name:'Szczegóły'}).click();
  await page.locator('#details').waitFor();
  await page.locator('#shippingForm').waitFor();
  await page.locator('#shippingCarrier').fill('InPost');
  await page.locator('#trackingNumber').fill('RESP-2026');
  await Promise.all([
   page.waitForRequest(req=>req.url().endsWith('/drop_save_order_logistics') && req.postDataJSON().p_tracking==='RESP-2026'),
   page.locator('#saveShipping').click()
  ]);
  await visibleWidth(page,'#details');
  await page.locator('#closeDetails').click();
  assert.equal(await page.locator('#details').isVisible(),false);
  if (width<=900) assert.equal(await page.locator('#rows td').first().getAttribute('data-label'),'Numer zamówienia');
  await visibleWidth(page,'#panel');

  await menu(page,'inventory',mobile);
  await page.getByRole('heading',{name:'Magazyn',exact:true}).waitFor();
  await page.locator('[data-operation=inventory]').waitFor();
  await menu(page,'cases',mobile);
  await page.getByRole('heading',{name:'Zwroty i reklamacje',exact:true}).waitFor();
  assert.equal(await page.locator('[data-queue-group=cases]').evaluate(el=>el.open),true);
  await menu(page,'communication',mobile);
  await page.getByRole('heading',{name:'Centrum komunikacji',exact:true}).waitFor();
  await page.locator('#communicationTabs').getByRole('button',{name:'Historia wysyłek'}).click();
  await visibleWidth(page,'#communicationPanel');
  await menu(page,'finance',mobile);
  await page.locator('#financeTabs').getByRole('button',{name:'Zamówienia',exact:true}).click();
  await page.locator('#financeContent table').waitFor();
  await visibleWidth(page,'#financePanel');
  await page.locator('#profileNav').click();
  await page.locator('#profileDialog').waitFor();
  await page.locator('#logout').click();
  await page.locator('#login').waitFor();
  assert.equal(await page.locator('#adminShell').isVisible(),false);
  assert.deepEqual(errors,[]);
  console.log(width+' px passed');
 } finally {await page.close();}
}

(async()=>{
 const browser=await chromium.launch({executablePath:process.env.DROP_CHROMIUM_PATH,args:['--no-sandbox']});
 try {
  if (process.env.DROP_SCREENSHOT_DATA && process.env.DROP_SCREENSHOT_DIR) {
   const actual=JSON.parse(await fs.readFile(process.env.DROP_SCREENSHOT_DATA,'utf8'));
   for (const [width,height,file] of [[1440,900,'drop-admin-desktop.png'],[390,920,'drop-admin-mobile.png']]) {
    const page=await browser.newPage({viewport:{width,height},isMobile:width<500,hasTouch:width<500,deviceScaleFactor:width<500?2:1});
    await routes(page,actual,[]);
    await login(page);
    await page.locator('#dashboardRecent table').waitFor();
    await page.screenshot({path:process.env.DROP_SCREENSHOT_DIR+'/'+file,animations:'disabled'});
    await page.close();
   }
   console.log('Desktop and mobile screenshots saved');
   return;
  }
  for (const width of [375,390,430,768,1024,1440,1920]) await exercise(browser,width);
 } finally {await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
