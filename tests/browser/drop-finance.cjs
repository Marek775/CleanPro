const { chromium, devices } = require(process.env.DROP_PLAYWRIGHT_MODULE || 'playwright');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');

const host = 'http://localhost:3000';
const orderId = 'c0d0afe4-d9e1-4e1f-ba6c-c81a66a85c83';
const order = { id:orderId,store_id:'cleanpro',order_number:'CP-000123',created_at:'2026-12-01',
 order_day:'2026-12-01',total_grosz:25400,ordered:25400,fulfillment_status:'processing',payment_status:'pending',
 shipping_source:'self',receipts:0,refunds:0,revenue_gross:0,revenue_vat:0,revenue_net:0,gaps:['product_missing','review_missing'] };
const totals = {count:2,incomplete:1,losses:1,ordered:45400,cash_period:25000,refunds_period:3000,
 revenue_gross:22000,revenue_vat:1000,revenue_net:21000,actual_costs:4200,estimated_costs:1800,
 product_margin:null,after_ads:null,operating:null};
const orderFinance = {order,review:{revision:0,recognition:'receipt'},items:[{id:'p1',sku:'PLUS-XL',name:'Produkt XL',
 quantity:1}],entries:[],audit:[]};
const contexts = [
 {name:'desktop',options:{viewport:{width:1360,height:900}}},
 {name:'mobile',options:{...devices['iPhone 13']}},
 {name:'mobile-320',options:{viewport:{width:320,height:736},isMobile:true,hasTouch:true,deviceScaleFactor:1}}
];

(async ()=>{
 const browser=await chromium.launch({executablePath:process.env.DROP_CHROMIUM_PATH,args:['--no-sandbox']});
 try {
  for (const {name,options} of contexts) {
   const page=await browser.newPage(options);
   page.setDefaultTimeout(7500);
   const failures=[],reports=[],writes=[],imports=[];
   page.on('pageerror',error=>failures.push(error.message));
   await page.route('**/*',async route=>{
    const url=new URL(route.request().url()),path=url.pathname, data=route.request().postDataJSON();
    if (url.origin===host) {
     const file=await fs.readFile('.'+path).catch(()=>null);
     const type=path.endsWith('.html')?'text/html':path.endsWith('.css')?'text/css':'text/javascript';
     return file ? route.fulfill({body:file,contentType:type}) : route.fulfill({status:404});
    }
    let payload=[];
    if (path.endsWith('/auth/v1/token')) payload={access_token:'fixture.user.token'};
    if (path.endsWith('/drop_is_admin')) payload=true;
    if (path.endsWith('/stores')) payload=[{id:'cleanpro',name:'CleanPro'},{id:'gardenpro',name:'GardenPro'}];
    if (path.endsWith('/orders')) payload=[order];
    if (path.endsWith('/drop_logistics_work_queue')) payload=['overdue','new','shipping','ready','cases'].map(kind=>({kind,total:0,orders:[]}));
    if (path.endsWith('/drop_order_operations')) payload={notes:[],cases:[]};
    if (path.endsWith('/drop_store_operations')) payload={suppliers:[],inventory:[],movements:[],notifications:[]};
    if (path.endsWith('/drop_order_logistics')) payload={suppliers:[],history:[]};
    if (path.endsWith('/drop_finance_report')) {
     reports.push(data);
     const mock={overview:{totals,costs:[{kind:'delivery',actual:4200,estimate:1800,unknown:0}],
      trend:[{week:'2026-11-23',net:21000,contribution:-1000}]},
      orders:{total:1,rows:[order]},products:{total:1,rows:[{store_id:'cleanpro',sku:'PLUS-XL',name:'Plus XL',
       revenue_net:21000,sold:4,orders:1,margin:9000,result:-3000,incomplete:0}]},
      stores:{total:1,rows:[{id:'cleanpro',...totals}]},
      marketing:{total:1,rows:[{store_id:'cleanpro',campaign:'Promocja zimowa',spend:4200,conversions:2,
       revenue:21000,cpa:2100,roas:5,break_even_cpa:4600,break_even_roas:2.28}]},
      entries:{total:1,rows:[{id:'budget',store_id:'cleanpro',incurred_on:'2026-11-26',kind:'advertising',
       amount_grosz:4200,vat_grosz:0,net_grosz:4200,certainty:'actual',description:'Reklama sezonowa',actor_id:'tester'}]}};
     payload=mock[data.p_kind];
    }
    if (path.endsWith('/drop_finance_config')) payload={settings:{revision:0,currency:'PLN',recognition:'receipt',marketing_allocation:'none'},prices:[],audit:[]};
    if (path.endsWith('/drop_finance_order')) payload=orderFinance;
    if (path.endsWith('/drop_finance_write')) { writes.push(data); payload=null; }
    if (path.endsWith('/drop_finance_import')) { imports.push(data); payload=data.p_rows.length; }
    return route.fulfill({json:payload,headers:{'Access-Control-Allow-Origin':host}});
   });
   await page.goto(host+'/drop-admin.html');
   await page.locator('#email').fill('tester@example.invalid');
   await page.locator('#password').fill('fixture-secret');
   await page.locator('#submit').click();
   await page.locator('button[data-route=finance]:visible').click();
   await page.getByText('Wpływy potwierdzone',{exact:true}).waitFor();
   assert.equal(await page.locator('#financeFrom').inputValue().then(v=>/^\d{4}-\d{2}-\d{2}$/.test(v)),true);
   assert.equal(await page.locator('#financeNav').getAttribute('aria-current'),'page');
   await page.locator('#financeStore').selectOption('cleanpro');
   await page.locator('#financeSku').fill('PLUS-XL');
   await page.locator('#financeStatus').selectOption('processing');
   await page.getByRole('button',{name:'Zastosuj'}).click();
   await page.getByText('Alerty finansowe',{exact:true}).waitFor();
   assert.equal(reports.at(-1).p_sku,'PLUS-XL');
   assert.equal(reports.at(-1).p_status,'processing');
   await page.getByRole('button',{name:'Sprawdź zamówienia'}).click();
   await page.getByRole('button',{name:'Rozliczenie',exact:true}).click();
   await page.locator('#orderFinance').getByText(/Brak kosztu towaru/).waitFor();
   await page.getByText(/PLUS-XL.*koszt nieuzupełniony/).waitFor();
   await page.locator('#closeDetails').click();

   await page.getByRole('button',{name:'Produkty',exact:true}).click();
   await page.getByText('Plus XL',{exact:true}).waitFor();
   assert.ok(await page.locator('#financeContent .fin-negative').count());
   const [download] = await Promise.all([page.waitForEvent('download'),page.getByRole('button',{name:'Eksportuj CSV'}).click()]);
   assert.match(await fs.readFile(await download.path(),'utf8'),/PLUS-XL/);
   await page.getByRole('button',{name:'Sklepy',exact:true}).click();
   await page.getByRole('columnheader',{name:/wynik operacyjny/i}).waitFor();
   await page.locator('#financeTabs').getByRole('button',{name:'Marketing',exact:true}).click();
   await page.getByText('Promocja zimowa',{exact:true}).waitFor();
   await page.getByRole('button',{name:'Rejestr kosztów',exact:true}).click();
   await page.getByText('Dodaj koszt sklepu',{exact:true}).click();
   await page.locator('#financeContent').getByLabel('Brutto (PLN)',{exact:true}).fill('30,00');
   await page.locator('#financeContent').getByLabel('VAT (PLN)',{exact:true}).fill('0');
   await page.locator('#financeContent').getByLabel('Opis',{exact:true}).fill('Ręczny wpis');
   await page.getByRole('button',{name:'Zapisz',exact:true}).click();
   await page.getByText('Zapisano pozycję.',{exact:true}).waitFor();
   assert.equal(writes[0].p_store,'cleanpro');
   assert.equal(writes[0].p_data.gross_grosz,3000);

   await page.getByText('Importuj koszty z CSV',{exact:true}).click();
   await page.getByLabel('Plik CSV').setInputFiles({ name:'costs.csv',mimeType:'text/csv',buffer:Buffer.from(
    'reference;date;kind;gross;vat;certainty;description;order_id;campaign\nFIX-123;2026-11-29;complaint;12,00;0,00;actual;Obsługa reklamacji;;') });
   await page.getByRole('button',{name:'Importuj',exact:true}).click();
   await page.getByText('Przetworzono 1 wierszy CSV.',{exact:true}).waitFor();
   assert.equal(imports[0].p_rows[0].gross_grosz,1200);
   await page.getByRole('button',{name:'Ustawienia finansowe',exact:true}).click();
   await page.getByLabel('Domyślny VAT sprzedaży (%)').fill('23');
   await page.getByRole('button',{name:'Zapisz',exact:true}).click();
   await page.getByText('Zapisano ustawienia sklepu.',{exact:true}).waitFor();
   assert.equal(writes[1].p_data.sales_vat_bp,2300);
   await page.getByRole('button',{name:'Podsumowanie',exact:true}).click();
   await page.getByRole('heading',{name:'Podsumowanie',exact:true}).waitFor();
   const dimensions=await page.evaluate(()=>({
    documentWidth:document.documentElement.scrollWidth,
    viewportWidth:document.documentElement.clientWidth,
    kpiWidth:document.querySelector('.fin-kpi').getBoundingClientRect().width
   }));
   assert.ok(dimensions.documentWidth<=dimensions.viewportWidth+1,JSON.stringify(dimensions));
   assert.ok(dimensions.kpiWidth>90);
   assert.deepEqual(failures,[]);
   await page.locator('nav button[data-route=orders]:visible').click();
   await page.getByRole('heading',{name:'Centrum sprzedaży',exact:true}).waitFor();
   console.log(name+' passed');
   await page.close();
  }
 } finally { await browser.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
