(function (root, build) {
  if (typeof module === 'object' && module.exports) module.exports = build(require('./customer-mail'));
  else root.DropMailWorker = build(root.DropCustomerMail);
})(globalThis, function (transport) {
  'use strict';
  const { sendCustomerMail, readDeliveryEvent } = transport;

  async function deliverClaimedMail(job, key, rpc) {
    const result = await sendCustomerMail(job,key,async content => {
      const frozen = await rpc('drop_freeze_customer_mail_v22',{
        p_id:job.id,p_attempt:job.attempt,p_subject:content.subject,p_body:content.text,p_html:content.html
      });
      if (!frozen) throw new Error('Queue lease lost before rendering');
    });
    return rpc('drop_finish_customer_mail',{
      p_id:job.id,p_attempt:job.attempt,p_provider_id:result.id ?? null,p_retry:result.retry ?? false,
      p_error_code:result.error ?? null,p_retry_after:result.retryAfter ?? 0
    });
  }

  async function runMailWorker(rpc,config,pause=ms => new Promise(resolve => setTimeout(resolve,ms))) {
    const start = Date.now();
    let processed = 0;
    for (let i=0; i<4 && Date.now()-start<23000; i++) {
      const [job] = await rpc('drop_claim_background_mail',{p_sender_address:config.sender});
      if (!job) break;
      if (await deliverClaimedMail(job,config.key,rpc)) processed++;
      // A send may use two Resend requests. Space jobs to stay within the default limit.
      await pause(1250);
    }
    const [delivery] = await rpc('drop_claim_delivery_status',{});
    if (delivery) {
      const event = await readDeliveryEvent(delivery.provider_id,config.key);
      await rpc('drop_record_delivery_status',{p_id:delivery.id,p_last_event:event});
    }
    return { processed, deliveryChecked:Boolean(delivery) };
  }

  return { deliverClaimedMail, runMailWorker };
});
