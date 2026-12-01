// Runs on the designated Vercel Preview branch. The credential never enters the build output.
async function configure(env, fetcher) {
  if (env.VERCEL_ENV !== 'preview' || env.VERCEL_GIT_COMMIT_REF !== 'staging/cleanpro-order-integration') return false;
  const base = 'https://uxyqmwhnthlgzkfgszav.supabase.co';
  const service = env.DROP_STAGING_SERVICE_KEY;
  const resend = env.RESEND_API_KEY;
  if (env.DROP_STAGING_SUPABASE_URL?.replace(/\/$/,'') !== base || !service || !resend) {
    throw new Error('Preview mail worker configuration is incomplete');
  }
  const headers = {apikey:service,'Content-Type':'application/json'};
  if (!service.startsWith('sb_secret_')) headers.Authorization='Bearer ' + service;
  const response = await fetcher(base+'/rest/v1/rpc/drop_configure_preview_mail_worker',{
    method:'POST',headers,redirect:'error',signal:AbortSignal.timeout(10000),
    body:JSON.stringify({p_key:resend,p_sender:env.DROP_MAIL_FROM || 'onboarding@resend.dev'})
  });
  if (!response.ok || await response.json() !== true) throw new Error('Preview mail worker rejected configuration');
  return true;
}

if (require.main === module) configure(process.env,fetch).then(updated => {
  if (updated) console.log('Preview mail worker configured');
}).catch(() => {
  console.error('Unable to configure the dedicated Preview mail worker');
  process.exitCode = 1;
});
module.exports = configure;
