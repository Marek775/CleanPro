const { sendCustomerMail, UUID } = require('../server/customer-mail');

const { events } = require('../drop-mail-22');
const EVENTS = new Set(Object.keys(events));
const PREVIEW_BRANCH = 'staging/cleanpro-order-integration';

async function rpc(url, name, headers, body) {
  const response = await fetch(new URL('/rest/v1/rpc/' + name, url), {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...headers },
    body: JSON.stringify(body),
    redirect: 'error',
    signal: AbortSignal.timeout(8000)
  });
  if (!response.ok) {
    const error = new Error('RPC failed');
    error.status = response.status;
    throw error;
  }
  return response.json();
}

module.exports = async function customerMail(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  const { VERCEL_ENV, VERCEL_GIT_COMMIT_REF, VERCEL_URL, VERCEL_BRANCH_URL,
    DROP_STAGING_SUPABASE_URL: url, DROP_STAGING_SERVICE_KEY: serviceKey,
    DROP_MAIL_FROM: sender = 'onboarding@resend.dev', RESEND_API_KEY: resendKey } = process.env;
  if (VERCEL_ENV !== 'preview') return res.status(404).json({ error: 'mail_disabled' });

  const configuration = {
    branch: VERCEL_GIT_COMMIT_REF === PREVIEW_BRANCH,
    database: /^https:\/\/uxyqmwhnthlgzkfgszav\.supabase\.co\/?$/.test(url ?? '') && !!serviceKey,
    transport: !!resendKey && /^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$/i.test(sender)
  };
  if (Object.values(configuration).includes(false)) {
    console.warn('Preview mail configuration incomplete', configuration);
    return res.status(404).json({ error: 'mail_disabled' });
  }
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'method_not_allowed' });
  }
  const origins = [VERCEL_URL, VERCEL_BRANCH_URL].filter(Boolean).map(host => 'https://' + host);
  if (!origins.includes(req.headers.origin)) {
    console.warn('Preview mail rejected request origin');
    return res.status(403).json({ error: 'origin_not_allowed' });
  }
  if (!/^application\/json(?:\s*;|$)/i.test(req.headers['content-type'] ?? '')) {
    return res.status(415).json({ error: 'unsupported_content_type' });
  }
  const authorization = req.headers.authorization;
  const apikey = req.headers.apikey;
  if (!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization ?? '') ||
      !/^sb_publishable_[A-Za-z0-9_-]+$/.test(apikey ?? '')) {
    return res.status(401).json({ error: 'unauthorized' });
  }

  const body = req.body;
  if (!body || Object.keys(body).length !== 3 || typeof body.orderId !== 'string' ||
      !UUID.test(body.orderId) || !EVENTS.has(body.event) || !['enqueue', 'process', 'retry'].includes(body.action)) {
    return res.status(400).json({ error: 'invalid_request' });
  }
  try {
    const allowed = await rpc(url, 'drop_is_admin', { Authorization: authorization, apikey }, {});
    if (allowed !== true) return res.status(403).json({ error: 'forbidden' });
  } catch (error) {
    const status = [401, 403].includes(error.status) ? error.status : 502;
    if (status === 502) console.warn('Preview mail admin check unavailable', error.status ?? 'network');
    return res.status(status).json({ error: status === 502 ? 'database_unavailable' : 'unauthorized' });
  }

  const service = { apikey: serviceKey };
  if (!serviceKey.startsWith('sb_secret_')) service.Authorization = 'Bearer ' + serviceKey;
  const scope = { p_order_id: body.orderId, p_event: body.event };
  let stage = body.action;
  try {
    if (body.action === 'enqueue' &&
        !await rpc(url, 'drop_enqueue_customer_mail_v22', service, { ...scope, p_sender_address: sender })) {
      return res.status(404).json({ error: 'preview_not_found' });
    }
    if (body.action === 'retry' && !await rpc(url, 'drop_retry_customer_mail', service, scope)) {
      return res.status(409).json({ error: 'mail_retry_unavailable' });
    }
    stage = 'claim';
    const [job] = await rpc(url, 'drop_claim_customer_mail_v22', service, { ...scope, p_sender_address: sender });
    if (!job) return res.status(200).json({ processed: false });
    const result = await sendCustomerMail(job, resendKey, async content => {
      const frozen = await rpc(url, 'drop_freeze_customer_mail_v22', service, {
        p_id:job.id, p_attempt:job.attempt, p_subject:content.subject, p_body:content.text, p_html:content.html
      });
      if (!frozen) throw new Error('Queue lease lost before rendering');
    });
    stage = 'finish';
    const recorded = await rpc(url, 'drop_finish_customer_mail', service, {
      p_id: job.id, p_attempt: job.attempt, p_provider_id: result.id ?? null,
      p_retry: result.retry ?? false, p_error_code: result.error ?? null, p_retry_after: result.retryAfter ?? 0
    });
    return res.status(200).json({ processed: recorded });
  } catch (error) {
    console.warn('Preview mail queue unavailable', stage, error.status ?? 'network');
    return res.status(502).json({ error: 'mail_status_unavailable' });
  }
};
