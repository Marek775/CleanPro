const TEST_RECIPIENT = 'akcesoriapro@gmail.com';
const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function providerRequest(path, key, options = {}) {
  return fetch('https://api.resend.com' + path, {
    ...options,
    headers: { Authorization: 'Bearer ' + key, ...options.headers },
    redirect: 'error',
    signal: AbortSignal.timeout(8000)
  });
}

function available(window) {
  return Number.isSafeInteger(window?.used) && window.used >= 0 &&
    Number.isSafeInteger(window.limit) && window.used < window.limit;
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]));
}

function renderCustomerMail(job) {
  const brand = String(job.sender || '').split('<')[0].trim();
  const color = brand === 'GardenPro' ? '#426b35' : '#214e40';
  const paragraphs = String(job.body || '').split(/\n\s*\n/).map(part =>
    '<p style="margin:0 0 18px;line-height:1.6">' + escapeHtml(part).replace(/\r?\n/g, '<br>') + '</p>'
  ).join('');
  return '<!doctype html><html lang="pl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;background:#f3f5f4;font-family:Arial,sans-serif;color:#24312b"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td align="center" style="padding:24px 12px"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:600px;background:#ffffff;border-radius:12px;overflow:hidden"><tr><td style="background:'+color+';padding:28px;color:#ffffff;font-size:26px;font-weight:bold">'+escapeHtml(brand)+'</td></tr><tr><td style="padding:28px;font-size:16px"><h1 style="font-size:22px;line-height:1.35;margin:0 0 24px">'+escapeHtml(job.subject)+'</h1>'+paragraphs+'</td></tr><tr><td style="padding:18px 28px;background:#eaf0ed;color:#46584e;font-size:12px">Wiadomość transakcyjna · '+escapeHtml(brand)+'</td></tr></table></td></tr></table></body></html>';
}

async function sendCustomerMail(job, key) {
  let phase = 'quota';
  try {
    if (job.recipient !== TEST_RECIPIENT || !UUID.test(job.id)) {
      return { error: 'invalid_queue_entry' };
    }
    const usage = await providerRequest('/usage', key);
    if (!usage.ok) return providerFailure(usage, phase);
    const { emails } = await usage.json();
    // A hard-capped free plan prevents additional charges, including concurrent sends.
    if (emails?.daily?.limit !== 100 || emails?.monthly?.limit !== 3000) {
      return { error: 'quota_unverified' };
    }
    if (!available(emails.daily) || !available(emails.monthly)) {
      return { error: 'quota_exhausted' };
    }
    phase = 'send';
    const result = await providerRequest('/emails', key, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'Idempotency-Key': 'drop-preview/' + job.id },
      body: JSON.stringify({ from: job.sender, to: [TEST_RECIPIENT], subject: job.subject, text: job.body, html: renderCustomerMail(job) })
    });
    if (!result.ok) return providerFailure(result, phase);
    const { id } = await result.json();
    return UUID.test(id) ? { id } : { error: 'send_response_invalid', retry: true };
  } catch {
    return { error: phase + '_unavailable', retry: true };
  }
}

async function providerFailure(response, phase) {
  const data = await response.json().catch(() => null);
  const retryAfter = Number(response.headers.get('retry-after'));
  const quotaReached = ['daily_quota_exceeded', 'monthly_quota_exceeded'].includes(data?.name);
  const retry = !quotaReached && (response.status === 429 || response.status >= 500 ||
    data?.name === 'concurrent_idempotent_requests');
  return {
    error: quotaReached ? 'quota_exhausted' : phase + '_http_' + response.status,
    retry,
    retryAfter: Number.isSafeInteger(retryAfter) && retryAfter > 0 ? Math.min(retryAfter, 3600) : 0
  };
}

module.exports = { sendCustomerMail, renderCustomerMail, UUID };
