(function (root, build) {
  if (typeof module === 'object' && module.exports) module.exports = build(require('../drop-mail-22'));
  else root.DropCustomerMail = build(root.DropMail22);
})(globalThis, function (mail22) {
'use strict';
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

function renderLegacyCustomerMail(job) {
  const brand = String(job.sender || '').split('<')[0].trim();
  const color = brand === 'GardenPro' ? '#426b35' : '#214e40';
  const subject = String(job.subject || '');
  const kind = /paczka nadana|wysyłk|przesyłk/i.test(subject) ? 'shipping' : /płatność potwierdzona|potwierdzenie płatności|opłacono/i.test(subject) ? 'payment' : /zamówienie/i.test(subject) ? 'order' : 'other';
  const titles = {shipping:'Twoja paczka jest w drodze!',payment:'Dziękujemy za płatność!',order:'Dziękujemy za zamówienie!',other:'Informacja o zamówieniu'};
  const intros = {shipping:'Szczegóły nadania przesyłki',payment:'Podsumowanie płatności',order:'Podsumowanie zamówienia',other:'Szczegóły'};
  const paragraphs = String(job.body || '').split(/\n\s*\n/).map(part =>
    '<p style="margin:0 0 16px;line-height:1.6">' + escapeHtml(part).replace(/\r?\n/g, '<br>') + '</p>'
  ).join('');
  return '<!doctype html><html lang="pl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body style="margin:0;background:#f3f5f4;font-family:Arial,sans-serif;color:#24312b"><table role="presentation" width="100%" cellspacing="0" cellpadding="0"><tr><td align="center" style="padding:24px 12px"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width:600px;background:#ffffff;border-radius:12px;overflow:hidden"><tr><td align="center" style="background:'+color+';padding:28px;color:#ffffff;font-size:28px;font-weight:bold">'+escapeHtml(brand)+'</td></tr><tr><td align="center" style="padding:32px 24px 16px"><p style="color:'+color+';font-size:13px;font-weight:bold;margin:0 0 12px">WIADOMOŚĆ TRANSAKCYJNA</p><h1 style="font-size:26px;line-height:1.3;margin:0 0 12px">'+titles[kind]+'</h1><p style="font-size:12px;overflow-wrap:anywhere;word-break:break-word;margin:0">'+escapeHtml(subject)+'</p></td></tr><tr><td style="padding:12px 24px 28px"><table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background:#edf3ef;border-radius:8px"><tr><td style="padding:20px;font-size:16px"><h2 style="font-size:18px;margin:0 0 18px">'+intros[kind]+'</h2>'+paragraphs+'</td></tr></table></td></tr><tr><td align="center" style="padding:20px 24px;background:#eaf0ed;color:#46584e;font-size:13px">Dziękujemy za zaufanie!<br>Zespół '+escapeHtml(brand)+'</td></tr></table></td></tr></table></body></html>';
}

// Keep the previous renderer available for jobs without a persisted template version.
function renderCustomerMail(job) {
  if (job.template_version === 4) return job.rendered_html ?? mail22.render(job.template_data).html;
  const html = renderLegacyCustomerMail(job);
  if (job.template_version !== 3) return html;
  const lines = String(job.body || '').split(/\r?\n/);
  const total = lines.find(line => /^Łącznie: \d+(?:[ ,.]\d+)* zł\.$/.test(line));
  const tracking = lines.find(line => [
    'https://inpost.pl/sledzenie-przesylek',
    'https://www.dpd.com/pl/pl/obsluga-klienta/zarzadzaj-przesylka-dpd-polska/'
  ].includes(line));
  let result = html;
  if (total) result = result.replace(escapeHtml(total), '<strong style="font-size:23px">'+escapeHtml(total)+'</strong>');
  if (tracking && /paczka nadana/i.test(job.subject || '')) {
    result = result.replace(escapeHtml(tracking), '<a style="display:inline-block;background:#214e40;color:#ffffff;padding:12px 18px;border-radius:6px;text-decoration:none" href="'+escapeHtml(tracking)+'">Śledź przesyłkę</a>');
  }
  return result;
}

async function sendCustomerMail(job, key, freeze) {
  let phase = 'quota';
  try {
    if (job.recipient !== TEST_RECIPIENT || !UUID.test(job.id)) {
      return { error: 'invalid_queue_entry' };
    }
    let content;
    try {
      content = job.template_version === 4 && !job.rendered_html ? mail22.render(job.template_data) :
        {subject:job.subject, text:job.body, html:renderCustomerMail(job)};
    } catch {
      return { error: 'invalid_template_data' };
    }
    if (job.template_version === 4 && !job.rendered_html) {
      phase = 'snapshot';
      await freeze(content);
      phase = 'quota';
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
      body: JSON.stringify({ from: job.sender, to: [TEST_RECIPIENT], ...content })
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

async function readDeliveryEvent(providerId, key) {
  if (!UUID.test(providerId)) return null;
  try {
    const response = await providerRequest('/emails/' + providerId,key);
    if (!response.ok) return null;
    const { last_event: event } = await response.json();
    return ['sent','queued','scheduled','delivered','delivery_delayed','bounced','failed',
      'complained','suppressed','opened','clicked','canceled'].includes(event) ? event : null;
  } catch {
    return null;
  }
}

return { sendCustomerMail, renderCustomerMail, readDeliveryEvent, UUID };
});
