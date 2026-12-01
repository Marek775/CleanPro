const { test } = require('node:test');
const assert = require('node:assert/strict');
const mail = require('../drop-mail-22');
const { runMailWorker } = require('../server/customer-mail-worker');
const configure = require('../scripts/configure-preview-mail-worker.cjs');

const payload = {
  event:'order_recorded',render_revision:2,number:'CP-000123',payment:'pending',method:'cod',fulfillment:'new',
  subtotal:19900,shipping:0,fee:500,discount:0,total:20400,
  brand:{name:'CleanPro',email:'kontakt@example.invalid',images:{basic:'https://example.invalid/real.jpg'}},
  items:[{sku:'basic',name:'Zestaw <Basic>',unit:19900,quantity:1}]
};

test('order template keeps the current design and improves COD totals and line items', () => {
  const {html,text} = mail.render(payload);
  assert.doesNotMatch(html,/Rabat/);
  assert.match(html,/Opłata za pobranie/);
  assert.match(html,/font-size:21px[^>]*">204,00\s*zł/);
  assert.match(html,/<img[^>]+real\.jpg[^>]+><\/td><td[^>]*><strong>Zestaw &lt;Basic&gt;<\/strong>/);
  assert.match(html,/Płatność<br>Przy odbiorze/);
  assert.match(text,/Zapłacisz przy odbiorze/);
  assert.match(mail.render({...payload,render_revision:undefined}).html,/Opłata za płatność/);
  assert.match(mail.render({...payload,discount:1800}).html,/Rabat/);
});

test('shipment template uses official InPost logo and does not invent an unknown carrier logo', () => {
  const template = {...payload,event:'shipment_dispatched',fulfillment:'shipped',tracking:'TEST-123'};
  const known = mail.render({...template,carrier:'InPost'});
  assert.match(known.html,/src="https:\/\/inpost\.pl\/sites\/default\/files\/InPost_logotype_2026_white\.png"/);
  assert.match(known.html,/Śledź przesyłkę/);
  assert.match(known.text,/Przy odbiorze zapłacisz/);
  assert.doesNotMatch(mail.render({...template,carrier:'Inny'}).html,/InPost_logotype/);
});

test('delivery stays unpaid for unconfirmed COD and moves the contact CTA below next steps', () => {
  const {html,text} = mail.render({...payload,event:'order_delivered',fulfillment:'delivered'});
  assert.match(html,/Płatność<br>Przy odbiorze/);
  assert.match(html,/Dostawa<br>Zakończono/);
  assert.doesNotMatch(text,/Opłacone|Opłata za pobranie|Produkty:/);
  assert.match(text,/Dziękujemy za zakupy/);
  assert.ok(html.indexOf('Co dalej?') < html.indexOf('Skontaktuj się z nami'));
  assert.match(html,/mailto:kontakt@example\.invalid/);
});

test('unpaid cancellation requires no further action', () => {
  const {text} = mail.render({...payload,event:'order_cancelled',method:'transfer',fulfillment:'cancelled'});
  assert.match(text,/Płatność nie jest wymagana/);
  assert.match(text,/Nie musisz podejmować żadnych dodatkowych działań/);
  assert.doesNotMatch(text,/zwrot/i);
});

test('background worker freezes, retries after a simulated provider 503, and records delivery separately', async t => {
  const id='900d7c66-42d5-4ffc-b90a-a62e0f0d7d2a';
  const providerId='8c8993fa-7990-467a-9b38-67b76846e1ca';
  const fixture = {id,template_version:4,template_data:payload,recipient:'akcesoriapro@gmail.com',
    sender:'CleanPro <onboarding@resend.dev>',attempt:1};
  const quota = { emails:{daily:{used:1,limit:100},monthly:{used:1,limit:3000}} };
  let candidates=[fixture], finished=[], frozen, sendCount=0, delivery=null, deliveryResult;
  t.mock.method(global,'fetch',async (url,options) => {
    if (url.endsWith('/usage')) return Response.json(quota);
    if (url.endsWith('/emails')) {
      assert.equal(options.headers['Idempotency-Key'],'drop-preview/' + id);
      assert.deepEqual(JSON.parse(options.body),{
        from:fixture.sender,to:[fixture.recipient],subject:frozen.p_subject,html:frozen.p_html,text:frozen.p_body
      });
      return ++sendCount === 1 ? Response.json({}, {status:503}) : Response.json({id:providerId});
    }
    assert.ok(url.endsWith('/emails/' + providerId));
    return Response.json({last_event:'delivered'});
  });
  const rpc = async (name, body) => {
    if (name==='drop_claim_background_mail') return candidates.splice(0,1);
    if (name==='drop_freeze_customer_mail_v22') {
      assert.equal(sendCount,0);
      frozen=body;
      return true;
    }
    if (name==='drop_finish_customer_mail') {
      finished.push(body);
      return true;
    }
    if (name==='drop_claim_delivery_status') return delivery ? [delivery] : [];
    if (name==='drop_record_delivery_status') {
      deliveryResult=body;
      return null;
    }
    assert.fail(name);
  };
  const config={key:'fixture',sender:'onboarding@resend.dev'};
  await runMailWorker(rpc,config,async () => {});
  assert.equal(finished[0].p_provider_id,null);
  assert.equal(finished[0].p_retry,true);
  candidates=[{...fixture,attempt:2,subject:frozen.p_subject,body:frozen.p_body,rendered_html:frozen.p_html}];
  await runMailWorker(rpc,config,async () => {});
  assert.equal(finished[1].p_provider_id,providerId);
  assert.equal(deliveryResult,undefined);
  delivery={id,provider_id:providerId};
  await runMailWorker(rpc,config,async () => {});
  assert.deepEqual(deliveryResult,{p_id:id,p_last_event:'delivered'});
});

test('build synchronizes worker credentials only to the established Preview project', async () => {
  const env = {
    VERCEL_ENV:'preview',VERCEL_GIT_COMMIT_REF:'staging/cleanpro-order-integration',
    DROP_STAGING_SUPABASE_URL:'https://uxyqmwhnthlgzkfgszav.supabase.co',
    DROP_STAGING_SERVICE_KEY:'sb_secret_fixture',RESEND_API_KEY:'re_example_fixture'
  };
  const fetcher=async (url,options) => {
    assert.equal(url,env.DROP_STAGING_SUPABASE_URL+'/rest/v1/rpc/drop_configure_preview_mail_worker');
    assert.equal(options.redirect,'error');
    assert.equal(options.headers.apikey,env.DROP_STAGING_SERVICE_KEY);
    assert.deepEqual(JSON.parse(options.body),{p_key:env.RESEND_API_KEY,p_sender:'onboarding@resend.dev'});
    return Response.json(true);
  };
  assert.equal(await configure({...env,VERCEL_ENV:'production'},() => assert.fail()),false);
  assert.equal(await configure({...env,VERCEL_GIT_COMMIT_REF:'other'},() => assert.fail()),false);
  await assert.rejects(configure({...env,DROP_STAGING_SUPABASE_URL:'https://wrong.example'},() => assert.fail()));
  assert.equal(await configure(env,fetcher),true);
});
