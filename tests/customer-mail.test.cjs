const assert = require('node:assert/strict');
const { test } = require('node:test');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const handler = require('../api/customer-mail');
const { sendCustomerMail, renderCustomerMail } = require('../server/customer-mail');

const orderId = 'c0d0afe4-d9e1-4e1f-ba6c-c81a66a85c83';
const queueId = '359d27fc-1573-46a1-b0f6-822c10ef0367';
const providerId = '4feed96b-527b-44ea-aaa8-7866761e31a3';
const job = { id: queueId, recipient: 'akcesoriapro@gmail.com', sender: 'GardenPro <onboarding@resend.dev>',
  subject: '[TEST] Zamówienie', body: '129,00 zł', attempt: 1 };
const quota = { emails: { daily: { used: 1, limit: 100 }, monthly: { used: 1, limit: 3000 } } };

function setup(t, overrides = {}) {
  const values = {
    VERCEL_ENV: 'preview', VERCEL_GIT_COMMIT_REF: 'staging/cleanpro-order-integration',
    VERCEL_URL: 'drop-preview.vercel.app', DROP_STAGING_SUPABASE_URL: 'https://uxyqmwhnthlgzkfgszav.supabase.co',
    DROP_STAGING_SERVICE_KEY: 'sb_secret_fixture', RESEND_API_KEY: 'fixture-key',
    DROP_MAIL_FROM: 'onboarding@resend.dev', ...overrides
  };
  const old = Object.fromEntries(Object.keys(values).map(key => [key, process.env[key]]));
  Object.assign(process.env, values);
  t.after(() => {
    for (const [key, value] of Object.entries(old)) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  });
}

async function invoke(overrides = {}) {
  const req = {
    method: 'POST',
    headers: { origin: 'https://drop-preview.vercel.app', 'content-type': 'application/json',
      authorization: 'Bearer fixture.user.token', apikey: 'sb_publishable_fixture' },
    body: { orderId, event: 'order_recorded', action: 'enqueue' },
    ...overrides
  };
  const res = {
    setHeader() {},
    status(code) { this.code = code; return this; },
    json(body) { this.body = body; return this; }
  };
  await handler(req, res);
  return [res.code, res.body];
}

test('permits the same-origin mail request under the Drop Admin content policy', () => {
  const panel = readFileSync(join(__dirname, '../drop-admin.html'), 'utf8');
  assert.match(panel, /connect-src 'self' https:\/\/uxyqmwhnthlgzkfgszav\.supabase\.co;/);
});

test('disables the endpoint outside the configured Preview branch', async t => {
  setup(t, { VERCEL_GIT_COMMIT_REF: 'other-preview' });
  assert.equal((await invoke())[0], 404);
  process.env.VERCEL_GIT_COMMIT_REF = 'staging/cleanpro-order-integration';
  process.env.VERCEL_ENV = 'production';
  assert.equal((await invoke())[0], 404);
});

test('rejects request-supplied recipients and non-admins before queue access', async t => {
  setup(t);
  const remote = t.mock.method(global, 'fetch', async () => Response.json(false));
  assert.equal((await invoke({ body: { orderId, event: 'order_recorded', action: 'enqueue', to: 'x@example.com' } }))[0], 400);
  assert.equal(remote.mock.callCount(), 0);
  assert.equal((await invoke({ headers: { origin: 'https://foreign.example' } }))[0], 403);
  assert.equal(remote.mock.callCount(), 0);
  assert.equal((await invoke())[0], 403);
  assert.equal(remote.mock.callCount(), 1);
});

test('processes the snapshot and records acceptance, then skips a duplicate', async t => {
  setup(t);
  let claims = 0;
  let finishes = 0;
  const remote = t.mock.method(global, 'fetch', async (url, opts) => {
    const path = new URL(url).pathname.split('/').at(-1);
    switch (path) {
      case 'drop_is_admin':
        assert.equal(opts.headers.Authorization, 'Bearer fixture.user.token');
        return Response.json(true);
      case 'drop_enqueue_customer_mail':
        assert.equal(opts.headers.apikey, 'sb_secret_fixture');
        assert.equal(opts.headers.Authorization, undefined);
        assert.deepEqual(JSON.parse(opts.body), { p_order_id: orderId, p_event: 'order_recorded',
          p_sender_address: 'onboarding@resend.dev' });
        return Response.json(true);
      case 'drop_claim_customer_mail': return Response.json(claims++ === 0 ? [job] : []);
      case 'usage': return Response.json(quota);
      case 'emails':
        assert.equal(opts.headers['Idempotency-Key'], 'drop-preview/' + queueId);
        assert.deepEqual(JSON.parse(opts.body), { from: job.sender, to: [job.recipient], subject: job.subject, text: job.body, html: renderCustomerMail(job) });
        return Response.json({ id: providerId });
      case 'drop_finish_customer_mail':
        finishes++;
        assert.deepEqual(JSON.parse(opts.body), { p_id: queueId, p_attempt: 1, p_provider_id: providerId,
          p_retry: false, p_error_code: null, p_retry_after: 0 });
        return Response.json(true);
      default: assert.fail(path);
    }
  });
  assert.deepEqual(await invoke(), [200, { processed: true }]);
  assert.deepEqual(await invoke(), [200, { processed: false }]);
  assert.equal(finishes, 1);
  assert.equal(remote.mock.calls.filter(({ arguments: [url] }) => String(url).endsWith('/emails')).length, 1);
});

test('retries temporary failures with the same provider key and records rate-limit backoff', async t => {
  const keys = [];
  t.mock.method(global, 'fetch', async (url, opts) => {
    if (url.endsWith('/usage')) return Response.json(quota);
    keys.push(opts.headers['Idempotency-Key']);
    return keys.length === 1
      ? Response.json({ name: 'rate_limit_exceeded' }, { status: 429, headers: { 'Retry-After': '60' } })
      : Response.json({ id: providerId });
  });
  assert.deepEqual(await sendCustomerMail(job, 'fixture'), { error: 'send_http_429', retry: true, retryAfter: 60 });
  assert.deepEqual(await sendCustomerMail({ ...job, attempt: 2 }, 'fixture'), { id: providerId });
  assert.deepEqual(keys, ['drop-preview/' + queueId, 'drop-preview/' + queueId]);
});

test('fails closed with an invalid recipient, exhausted quota, or unverified billing', async t => {
  let usage = { ...quota.emails.daily, used: 100 };
  const remote = t.mock.method(global, 'fetch', async url => {
    assert.ok(url.endsWith('/usage'));
    return Response.json({ emails: { daily: usage, monthly: quota.emails.monthly } });
  });
  assert.equal((await sendCustomerMail({ ...job, recipient: 'other@example.com' }, 'fixture')).error, 'invalid_queue_entry');
  assert.equal(remote.mock.callCount(), 0);
  assert.deepEqual(await sendCustomerMail(job, 'fixture'), { error: 'quota_exhausted' });
  usage = { used: 0, limit: null };
  assert.deepEqual(await sendCustomerMail(job, 'fixture'), { error: 'quota_unverified' });
});


test('denied usage never attempts to send and preserves a distinct failure code', async t => {
  const remote = t.mock.method(global, 'fetch', async url => {
    assert.ok(url.endsWith('/usage'));
    return Response.json({ name: 'restricted_api_key' }, { status: 401 });
  });
  assert.deepEqual(await sendCustomerMail(job, 'fixture'), { error: 'quota_http_401', retry: false, retryAfter: 0 });
  assert.equal(remote.mock.callCount(), 1);
});

test('manual retry requires an eligible existing job before claiming', async t => {
  setup(t);
  let eligible = false;
  const remote = t.mock.method(global, 'fetch', async (url, opts) => {
    const path = new URL(url).pathname.split('/').at(-1);
    if (path === 'drop_is_admin') return Response.json(true);
    assert.deepEqual(JSON.parse(opts.body), { p_order_id: orderId, p_event: 'order_recorded' });
    if (path === 'drop_retry_customer_mail') return Response.json(eligible);
    if (path === 'drop_claim_customer_mail') return Response.json([]);
    assert.fail(path);
  });
  const req = { body: { orderId, event: 'order_recorded', action: 'retry' } };
  assert.deepEqual(await invoke(req), [409, { error: 'mail_retry_unavailable' }]);
  assert.equal(remote.mock.callCount(), 2);
  eligible = true;
  assert.deepEqual(await invoke(req), [200, { processed: false }]);
  assert.equal(remote.mock.callCount(), 5);
});

test('HTML layout escapes untrusted content and preserves text lines', () => {
  const html = renderCustomerMail({...job, subject: '<script>alert(1)</script>', body: 'A & B\nDruga linia'});
  assert.ok(html.includes('GardenPro'));
  assert.ok(html.includes('&lt;script&gt;'));
  assert.ok(!html.includes('<script>'));
  assert.ok(html.includes('A &amp; B<br>Druga linia'));
});
