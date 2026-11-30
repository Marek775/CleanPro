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
      body: JSON.stringify({ from: job.sender, to: [TEST_RECIPIENT], subject: job.subject, text: job.body })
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

module.exports = { sendCustomerMail, UUID };
