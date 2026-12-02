(function(){
'use strict';
const $=id=>document.getElementById(id),cfg=window.DropAdminConfig||{};
const msg=t=>$('message').textContent=t;
let base,token=null,generation=0;
try{const u=new URL(cfg.url);if(u.protocol!=='https:'||!/^([a-z0-9]+)\.supabase\.co$/.test(u.hostname)||u.pathname!=='/'||u.search||u.hash||u.username||u.password||!/^sb_publishable_[A-Za-z0-9_-]+$/.test(cfg.publishableKey))throw Error();base=u.origin}catch{msg('Panel nieaktywny. Brak konfiguracji środowiska Supabase.');return}
async function request(path,method='GET',body,access=token){
 const headers={apikey:cfg.publishableKey,'Content-Type':'application/json'};
 if(access)headers.Authorization='Bearer '+access;
 const r=await fetch(base+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body),cache:'no-store',redirect:'error'});
 if (!r.ok) {
  const error = new Error('Request failed');
  error.status = r.status;
  if (path.startsWith('/auth/v1/token?')) {
   const data = await r.json().catch(() => null);
   error.code = data?.error_code;
  }
  throw error;
 }
 return r.status===204?null:r.json()
}
const pageSize = 50;
const orderColumns = 'id,order_number,source_order_number,store_id,created_at,total_grosz,currency,payment_status,fulfillment_status,' +
 'checkout_delivery,checkout_payment_method,shipping_grosz,fee_grosz,discount_grosz,shipping_source,' +
 'shipping_revision,shipping_carrier,tracking_number,supplier_reference,shipping_supplier_id,supplier_handoff_at,stripe_test_started_at';
const orderPath = '/rest/v1/orders?';
const money = n => (Number(n)/100).toLocaleString('pl-PL',{style:'currency',currency:'PLN'});
const labels = {pending:'Oczekująca',paid:'Opłacone',failed:'Nieudana',refunded:'Zwrot',new:'Nowe',
 processing:'W realizacji',shipped:'Wysłane',delivered:'Dostarczone',cancelled:'Anulowane'};
let current = [], stores = [], pageCursors = [null], listRequest = 0, filterTimer;

function sessionExpired(error) {
 if (error.status !== 401 && error.status !== 403) return false;
 clear();
 msg('Sesja wygasła lub brak dostępu. Zaloguj się ponownie.');
 return true;
}

const dashboard = window.createDropDashboard({request,storeName,labels,openOrder,sessionExpired});
const queue = window.createDropAdminQueue({
 request,storeName,openOrder,sessionExpired,shippingBlockerText,onSummary:dashboard.setQueue
});
const communication = window.createDropCommunication({request, sendMail:sendOrderMail, openOrder, sessionExpired});
const finance = window.createDropFinance({request,storeName,sessionExpired,openOrder});
const operations = window.createDropAdminOperations({
 request, labels, sessionExpired, onCaseChanged: queue.refresh, openFinance
});

const pages = {
 dashboard:['dashboardPanel','dashboardHeading'], orders:['panel','salesHeading'],
 finance:['financePanel','financeHeading'], marketing:['financePanel','financeHeading','marketing'],
 'financial-orders':['financePanel','financeHeading','orders'],
 'financial-entries':['financePanel','financeHeading','entries'],
 logistics:['logisticsPanel','queueHeading'], cases:['logisticsPanel','queueHeading'],
 operations:['operations','operationsHeading'], suppliers:['operations','operationsHeading'],
 inventory:['operations','operationsHeading'], settings:['operations','operationsHeading'],
 communication:['communicationPanel','communicationHeading']
};
const pageTitles = {
 logistics:'Logistyka',cases:'Zwroty i reklamacje',operations:'Operacje sklepu',
 suppliers:'Dostawcy',inventory:'Magazyn',settings:'Ustawienia'
};
let route = '';

function openFinance(store) {
 navigate('finance',store);
}

function navigate(next, store) {
 if (!token || !Object.hasOwn(pages,next)) return;
 const [panel,heading,financeTab] = pages[next];
 const previous=route;
 if (route==='dashboard' && next!==route) dashboard.close();
 if (route==='communication' && next!==route) $('communication').open=false;
 if (panel!=='financePanel' && pages[route]?.[0]==='financePanel') finance.close();
 for (const id of new Set(Object.values(pages).map(page=>page[0]))) $(id).hidden=id!==panel;
 route=next;
 window.DropAdminShell.route(next.startsWith('financial-')?'finance':next);
 if (panel==='financePanel') {
  if (next.startsWith('financial-')) {
   store=$('activeStore').value;
   $('financeFrom').value=$('dashboardFrom').defaultValue;
   $('financeTo').value=$('dashboardTo').defaultValue;
   $('financeSku').value=$('financeStatus').value='';
  }
  finance.open(store,financeTab);
 }
 if (next==='dashboard' && previous!==next) dashboard.open();
 if (next==='communication') $('communication').open=true;
 if (panel==='operations') {
  $(heading).textContent=pageTitles[next];
  operations.focus(next==='operations'?'':next);
 }
 if (panel==='logisticsPanel') {
  $(heading).textContent=pageTitles[next];
  queue.focus(next==='cases'?'cases':'');
 }
 window.scrollTo(0,0);
 $('workspace').scrollTo(0,0);
 $(heading).focus({preventScroll:true});
}

window.DropAdminShell.mount({navigate,search(text) {
 $('searchOrder').value=text;
 navigate('orders');
 filterChanged();
}});

$('activeStore').onchange=()=>{
 const store=$('activeStore').value;
 dashboard.setStore(store);
 $('storeFilter').value=$('queueStore').value=$('financeStore').value=store;
 filterChanged();
 $('financeStore').dispatchEvent(new Event('change'));
 $('queueStore').dispatchEvent(new Event('change'));
 for (const id of ['operationsStore','communicationStore']) {
  const field=$(id), next=store || field.options[0]?.value || '';
  if (field.value!==next) {
   field.value=next;
   field.dispatchEvent(new Event('change'));
  }
 }
};

function clear() {
 clearRecipient();
 clearOrderMail();
 clearOrderStoreSettings();
 clearTimeout(filterTimer);
 generation++;
 token = null;
 current = [];
 stores = [];
 pageCursors = [null];
 if ($('details').open) $('details').close();
 for (const id of ['detailItems','detailHistory','rows','orderOperations']) $(id).replaceChildren();
 $('detailSummary').textContent = $('summary').textContent = '';
 operations.clear();
 queue.clear();
 communication.clear();
 finance.clear();
 dashboard.clear();
 window.DropAdminShell.signOut();
 $('activeStore').replaceChildren();
 $('searchOrder').value=$('statusFilter').value='';
 for (const [panel] of Object.values(pages)) $(panel).hidden=true;
 route='';
 $('login').hidden = false;
 $('password').value = '';
 setPasswordVisible(false);
 loginFailure('');
}

async function loadStores() {
 const g = generation;
 const result = await request('/rest/v1/stores?select=id,name&order=name.asc');
 if (g !== generation || !token) return;
 stores = result;
 if (current.length) render(current,!$('nextPage').disabled);
 $('storeFilter').replaceChildren(new Option('Wszystkie',''),
  ...stores.map(store => new Option(store.name,store.id)));
 $('activeStore').replaceChildren(new Option('Wszystkie sklepy',''),
  ...stores.map(store=>new Option(store.name,store.id)));
 operations.setStores(stores);
 communication.setStores(stores);
 finance.setStores(stores);
 queue.setStores(stores);
}

async function load() {
 const g = generation, requestId = ++listRequest;
 const query = new URLSearchParams({select:orderColumns,order:'created_at.desc,id.desc',limit:pageSize+1});
 const search = $('searchOrder').value.trim();
 let path = orderPath;
 if (search && !/^(?:[a-f0-9-]{1,36}|[a-z]{2,6}(?:-[0-9]{0,19})?)$/i.test(search)) {
  render([],false,'Wpisz numer zamówienia.');
  return;
 }
 if (search) {
  path = '/rest/v1/rpc/drop_search_orders?';
  query.set('p_search',search);
 }
 if ($('storeFilter').value) query.set('store_id','eq.'+$('storeFilter').value);
 if ($('statusFilter').value) query.set('fulfillment_status','eq.'+$('statusFilter').value);
 const cursor = pageCursors.at(-1);
 if (cursor) query.set('or','(created_at.lt.'+cursor.created_at+',and(created_at.eq.'+
  cursor.created_at+',id.lt.'+cursor.id+'))');
 const rows = await request(path+query);
 if (g !== generation || requestId !== listRequest || !token) return;
 render(rows.slice(0,pageSize),rows.length>pageSize);
}

async function openOrder(id) {
 const g = generation;
 const order = await getOrder(id);
 if (g !== generation || !token) return;
 if (!order) throw new Error('Order unavailable');
 return details(order);
}

async function getOrder(id) {
 const query = new URLSearchParams({select:orderColumns,id:'eq.'+id});
 const [order] = await request(orderPath+query);
 return order;
}

function storeName(id) {
 return stores.find(store => store.id === id)?.name || id;
}

function render(rows,hasMore,feedback) {
 current = rows;
 $('rows').replaceChildren();
 for (const order of rows) {
  const row = document.createElement('tr');
  for (const value of [order.order_number || order.source_order_number || order.id,storeName(order.store_id),
   new Date(order.created_at).toLocaleString('pl-PL'),money(order.total_grosz)]) {
   const cell = document.createElement('td');
   cell.textContent = value;
   row.append(cell);
  }
  for (const state of [order.payment_status,order.fulfillment_status]) {
   const cell=document.createElement('td');
   cell.append(window.DropAdminShell.badge(state,labels[state]));
   row.append(cell);
  }
  const cell = document.createElement('td'), button = document.createElement('button');
  button.textContent = 'Szczegóły';
  button.onclick = () => details(order);
  cell.append(button);
  row.append(cell);
  $('rows').append(row);
 }
 $('summary').textContent = feedback || (rows.length
  ? 'Strona '+pageCursors.length+' · zamówienia '+rows.length : 'Brak zamówień dla bieżących filtrów.');
 $('previousPage').disabled = pageCursors.length === 1;
 $('nextPage').disabled = !hasMore;
 const active = rows.filter(order => order.fulfillment_status !== 'cancelled');
 $('kpiCount').textContent = rows.length;
 $('kpiValue').textContent = money(active.reduce((sum,order) => sum+Number(order.total_grosz),0));
 $('kpiPaid').textContent = money(active.filter(order => order.payment_status === 'paid')
  .reduce((sum,order) => sum+Number(order.total_grosz),0));
 $('kpiNew').textContent = rows.filter(order => order.fulfillment_status === 'new').length;
}

async function refreshList() {
 const g = generation;
 try {
  await load();
 } catch (error) {
  if (g === generation && !sessionExpired(error)) msg('Nie udało się odświeżyć zamówień.');
 }
}

const deliveryLabels = { locker: 'Paczkomat InPost', courier: 'Kurier' };
const paymentLabels = { blik: 'BLIK', transfer: 'Szybki przelew', card: 'Karta', cod: 'Za pobraniem' };
const shippingLabels = { supplier: 'Dostawca w moim imieniu', self: 'Wysyłam samodzielnie' };
let detailGeneration = 0;

const shippingBlockerLabels = {
 payment_pending: 'oczekuje na wpłatę', payment_failed: 'płatność nieudana',
 payment_refunded: 'płatność zwrócona', recipient: 'brak kompletnych danych odbiorcy',
 source: 'brak sposobu realizacji', carrier: 'brak przewoźnika',
 tracking: 'brak numeru śledzenia', supplier: 'brak numeru zlecenia dostawcy',
 supplier_assignment: 'nie przypisano dostawcy', supplier_handoff: 'nie potwierdzono przekazania dostawcy'
};
function shippingBlockerText(blockers) {
 return 'Blokady wysyłki: ' + blockers.map(code => shippingBlockerLabels[code] || code).join(', ') + '.';
}

function showReadiness(order, blockers) {
 const status = $('dispatchReadiness');
 if (!['new','processing'].includes(order.fulfillment_status)) return;
 status.hidden = false;
 if (!Array.isArray(blockers)) {
  status.textContent = 'Nie udało się ustalić gotowości do wysyłki.';
  return;
 }
 status.textContent = blockers.length ? shippingBlockerText(blockers) :
  order.fulfillment_status === 'processing' ? 'Gotowe do wysyłki.' : 'Dane kompletne. Rozpocznij realizację.';
}

function shippingDescription(order) {
 return [shippingLabels[order.shipping_source], order.shipping_carrier, order.tracking_number,
  order.supplier_reference && 'Zlecenie dostawcy ' + order.supplier_reference].filter(Boolean).join(' · ');
}

async function showStoreSettingsForOrder(order, suppliers, visible, updateReference) {
 const panel = $('orderStoreSettings'), content = $('orderStoreSettingsContent');
 const apply = $('applyShippingDefaults');
 panel.hidden = false;
 content.textContent = 'Pobieranie ustawień sklepu…';
 try {
  const settings = await request('/rest/v1/rpc/drop_store_fulfillment_settings','POST',{p_store_id:order.store_id});
  if (!visible()) return;
  if (!settings?.revision) {
   content.textContent = 'Brak konfiguracji. Uzupełnij ustawienia realizacji w operacjach sklepu.';
   return;
  }
  content.replaceChildren();
  const rows = [
   ['Domyślna realizacja',shippingLabels[settings.shipping_source]],
   ['Domyślny przewoźnik',settings.carrier],
   ['Domyślny dostawca',suppliers.find(item => item.id === settings.default_supplier_id)?.name],
   ['Termin nadania',settings.dispatch_target_hours + ' godz.'],
   ['Adres nadawcy',settings.sender_address],
   ['Adres zwrotów',settings.return_address],
   ['E-mail obsługi',settings.support_email]
  ];
  for (const [label,value] of rows) {
   const line = document.createElement('p');
   line.className = 'store-setting';
   line.textContent = label + ': ' + (value || 'Brak');
   content.append(line);
  }
  const source = $('shippingSource'), carrier = $('shippingCarrier'), supplier = $('shippingSupplier');
  if ($('shippingForm').hidden || (!settings.shipping_source && !settings.carrier)) return;
  apply.hidden = false;
  apply.onclick = () => {
   if (!visible() || $('saveShipping').disabled) return;
   if (!source.value && settings.shipping_source) source.value = settings.shipping_source;
   if (!carrier.value.trim() && settings.carrier) carrier.value = settings.carrier;
   if (source.value === 'supplier' && !supplier.value && settings.default_supplier_id)
    supplier.value = settings.default_supplier_id;
   updateReference();
  };
 } catch (error) {
  if (visible() && !sessionExpired(error)) content.textContent = 'Nie udało się pobrać ustawień sklepu.';
 }
}

function clearOrderStoreSettings() {
 const panel = $('orderStoreSettings'), apply = $('applyShippingDefaults');
 panel.hidden = true;
 panel.open = false;
 $('orderStoreSettingsContent').replaceChildren();
 apply.hidden = true;
 apply.onclick = null;
}

function showShipping(order, history, logistics, visible, reload, setBusy) {
 const session = generation;
 const form = $('shippingForm'), select = $('shippingSource'), reference = $('supplierReference');
 const carrier = $('shippingCarrier'), tracking = $('trackingNumber');
 const supplier = $('shippingSupplier'), handoff = $('supplierHandoff');
 const suppliers = logistics.suppliers;
 const assigned = suppliers.find(item => item.id === order.shipping_supplier_id);
 $('shippingDetails').hidden = false;

 $('shippingSummary').textContent = [shippingDescription(order),assigned?.name,
  order.supplier_handoff_at && 'Przekazano ' + new Date(order.supplier_handoff_at).toLocaleString('pl-PL')]
  .filter(Boolean).join(' · ') || 'Nie wybrano sposobu realizacji.';
 $('shippingHistory').replaceChildren();
 const timeline = history.map(entry => ({...entry,note:
  (entry.previous_source && entry.previous_source !== entry.shipping_source
   ? shippingLabels[entry.previous_source] + ' → ' : '') + shippingDescription(entry)}));
 for (const entry of logistics.history) {
  const changes = [];
  if (entry.previous_supplier !== entry.supplier)
   changes.push('Dostawca: ' + (entry.previous_supplier || 'brak') + ' → ' + (entry.supplier || 'brak'));
  if (entry.handoff_at !== entry.previous_handoff_at)
   changes.push(entry.handoff_at ? 'Przekazano zlecenie dostawcy' : 'Cofnięto potwierdzenie przekazania');
  timeline.push({...entry,note:changes.join(' · ')});
 }
 timeline.sort((a,b) => new Date(a.changed_at) - new Date(b.changed_at));
 for (const entry of timeline) {
  const li = document.createElement('li');
  li.textContent = new Date(entry.changed_at).toLocaleString('pl-PL') + ' · ' +
   entry.note + ' · ' + (entry.actor_id || 'Ustawienia sklepu');
  $('shippingHistory').append(li);
 }
 if (!timeline.length) {
  const li = document.createElement('li');
  li.textContent = 'Brak zmian danych wysyłki.';
  $('shippingHistory').append(li);
 }
 form.hidden = !['new', 'processing'].includes(order.fulfillment_status);
 select.value = order.shipping_source || '';
 carrier.value = order.shipping_carrier || '';
 tracking.value = order.tracking_number || '';
 reference.value = order.supplier_reference || '';
 supplier.replaceChildren(new Option('Wybierz dostawcę',''),
  ...suppliers.map(item => new Option(item.name,item.id)));
 supplier.value = order.shipping_supplier_id || '';
 handoff.value = order.supplier_handoff_at ? 'yes' : '';
 const updateReference = () => {
  const ownShipment = select.value !== 'supplier';
  $('shippingSupplierLabel').hidden = supplier.disabled = ownShipment;
  $('shippingSupplierHelp').hidden = ownShipment || suppliers.length > 0;
  $('supplierReferenceLabel').hidden = reference.disabled = ownShipment;
  $('supplierHandoffLabel').hidden = handoff.disabled = ownShipment;
  supplier.required = !ownShipment;
  reference.required = !ownShipment && handoff.value === 'yes';
 };
 select.onchange = updateReference;
 handoff.onchange = updateReference;
 supplier.onchange = () => {
  handoff.value = '';
  if (assigned && supplier.value !== assigned.id) reference.value = '';
  updateReference();
 };
 updateReference();
 showStoreSettingsForOrder(order,suppliers,visible,updateReference);
 form.onsubmit = async event => {
  event.preventDefault();
  if (!visible() || $('saveShipping').disabled) return;
  setBusy(true);
  try {
   await request('/rest/v1/rpc/drop_save_order_logistics', 'POST', {
    p_order_id: order.id, p_revision: order.shipping_revision, p_source: select.value,
    p_carrier: carrier.value.trim(), p_tracking: tracking.value.trim(),
    p_supplier_reference: select.value === 'supplier' ? reference.value.trim() : null,
    p_supplier_id: select.value === 'supplier' ? supplier.value : null,
    p_handed_off: select.value === 'supplier' && handoff.value === 'yes'
   });
   if (session === generation) queue.refresh();
   if (visible()) await reload('Zapisano dane wysyłki.');
  } catch (error) {
   if (!visible()) return;
   if (error.status === 401 || error.status === 403) {
    clear();
    msg('Sesja wygasła lub brak dostępu. Zaloguj się ponownie.');
   } else if (error.status === 409) {
    $('detailMessage').textContent = 'Zamówienie zmieniło się. Zamknij szczegóły i odśwież listę.';
    form.hidden = true;
   } else {
    $('detailMessage').textContent = error.status === 422
     ? 'Sprawdź dostawcę, numer zlecenia i dane wysyłki.' : 'Brak potwierdzenia zapisu wysyłki. Odśwież listę.';
   }
  } finally {
   if (visible()) setBusy(false);
  }
 };
}


function nextStatuses(order, blockers) {
 const testPending = order.store_id === 'cleanpro' && Boolean(order.checkout_payment_method) &&
  order.payment_status === 'pending';
 const canProcess = order.payment_status === 'paid' || (testPending && !order.stripe_test_started_at);
 switch (order.fulfillment_status) {
  case 'new':
   return [...(canProcess ? ['processing'] : []),
    ...((['failed', 'refunded'].includes(order.payment_status) ||
     (order.payment_status === 'pending' && !order.stripe_test_started_at)) ? ['cancelled'] : [])];
  case 'processing':
   return [...(Array.isArray(blockers) && blockers.length === 0 ? ['shipped'] : []),
    ...(testPending || order.payment_status === 'refunded' ? ['cancelled'] : [])];
  case 'shipped':
   return ['delivered'];
  default:
   return [];
 }
}

function clearRecipient() {
 $('recipientDetails').hidden = true;
 $('recipientFields').replaceChildren();
 $('supplierDraft').hidden = true;
 $('supplierOrderText').value = '';
 $('supplierCopyMessage').textContent = '';
}

function showRecipient(order, recipient, items, visible) {
 if (!order.checkout_delivery && !recipient) return;
 $('recipientDetails').hidden = false;
 const fieldList = $('recipientFields');
 if (!recipient) {
  const missing = document.createElement('dd');
  missing.textContent = 'Brak danych dostawy. Zamówienie zapisano bez danych odbiorcy.';
  fieldList.append(missing);
  return;
 }
 const fields = [
  ['Odbiorca', recipient.name], ['E-mail', recipient.email], ['Telefon', recipient.phone]
 ];
 if (order.checkout_delivery === 'locker') fields.push(['Paczkomat', recipient.lockerCode]);
 else fields.push(['Ulica i numer', recipient.street], ['Kod pocztowy', recipient.postalCode], ['Miasto', recipient.city]);
 for (const [label, value] of fields) {
  const term = document.createElement('dt'), description = document.createElement('dd');
  term.textContent = label;
  description.textContent = value;
  fieldList.append(term, description);
 }
 if (order.shipping_source !== 'supplier' || order.fulfillment_status === 'cancelled') return;

 const draft = $('supplierOrderText'), copyMessage = $('supplierCopyMessage');
 $('supplierDraft').hidden = false;
 draft.value = [
  'ZLECENIE TESTOWE – NIE NADAWAĆ',
  'Zamówienie ' + storeName(order.store_id) + ' ' + (order.order_number || order.id),
  'Proszę o przygotowanie wysyłki w imieniu sklepu ' + storeName(order.store_id) + '.',
  'Dostawa: ' + deliveryLabels[order.checkout_delivery],
  ...(order.checkout_payment_method === 'cod' ? ['Sposób płatności: za pobraniem (symulacja)'] : []),
  ...fields.map(([label, value]) => label + ': ' + value),
  '', 'Pozycje:',
  ...items.map(item => item.sku + ' · ' + item.name + ' · ' + item.quantity + ' szt.')
 ].join('\n');
 $('copySupplierOrder').onclick = async () => {
  try {
   await navigator.clipboard.writeText(draft.value);
   if (visible()) copyMessage.textContent = 'Skopiowano zlecenie.';
  } catch {
   if (!visible()) return;
   draft.select();
   copyMessage.textContent = 'Automatyczne kopiowanie jest niedostępne. Skopiuj zaznaczony tekst ręcznie.';
  }
 };
}

async function sendOrderMail(orderId, event, action) {
  const response = await fetch('/api/customer-mail', {
   method: 'POST',
   headers: { apikey: cfg.publishableKey, Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
   body: JSON.stringify({ orderId, event, action }),
   cache: 'no-store',
   redirect: 'error'
  });
  if (!response.ok) {
   const result = await response.json().catch(() => null);
   throw Object.assign(new Error('Mail request failed'), { status: response.status, code: result?.error });
  }
 }


let orderMailTimer;

function clearOrderMail() {
 clearTimeout(orderMailTimer);
 const panel = $('orderMail');
 panel.ontoggle = null;
 panel.open = false;
 $('orderMailReload').onclick = null;
 $('orderMailReload').disabled = false;
 $('orderMailEntries').replaceChildren();
 $('orderMailMessage').textContent = '';
}

function bindOrderMail(orderId, visible, startOpen) {
 const panel = $('orderMail'), status = $('orderMailMessage'), root = $('orderMailEntries');
 const refresh = $('orderMailReload');
 const states = {queued:'W kolejce', sending:'Wysyłanie', retry:'Oczekuje na ponowienie',
  sent:'Przyjęta przez Resend', failed:'Wysyłka nieudana', interrupted:'Przerwana'};
 const formatDate = value => new Date(value).toLocaleString('pl-PL');
 const feedback = new Map(), sendControls = new Map();
 const mailErrors = {
  mail_disabled:'Wysyłka jest niedostępna w tym wdrożeniu.',
  origin_not_allowed:'Otwórz panel z adresu chronionego Preview.',
  preview_not_found:'Brak podglądu tej wiadomości.',
  database_unavailable:'Baza wiadomości jest chwilowo niedostępna.',
  mail_status_unavailable:'Nie udało się potwierdzić wysyłki. Sprawdź historię.',
  mail_retry_unavailable:'Tej wiadomości nie można ponowić. Stan w kolejce mógł się zmienić.',
  quota_http_401:'Resend odrzucił klucz przy sprawdzaniu limitu. Sprawdź jego ważność i uprawnienia.',
  quota_http_403:'Resend nie zezwolił na sprawdzenie limitu.',
  quota_unverified:'Nie udało się potwierdzić bezpłatnego limitu Resend.',
  quota_exhausted:'Wyczerpano bezpłatny limit Resend.'
 };
 let busy = false;


 async function update(event, action) {
  if (!visible() || !panel.open || busy) return;
  busy = true;
  clearTimeout(orderMailTimer);
  refresh.disabled = true;
  for (const {button} of sendControls.values()) button.disabled = true;
  const control = sendControls.get(event);
  if (control) {
   control.button.textContent = 'Wysyłanie…';
   control.message.textContent = 'Trwa wysyłanie wiadomości testowej.';
  }
  status.textContent = action ? 'Przetwarzanie wiadomości…' : 'Pobieranie wiadomości…';
  let requestFailed = false;
  try {
   if (action) {
    feedback.delete(event);
    try {
     await sendOrderMail(orderId, event, action);
    } catch (error) {
     if (!visible()) return;
     if (['unauthorized','forbidden'].includes(error.code) && sessionExpired(error)) return;
     requestFailed = true;
     const message = mailErrors[error.code] || (error.status === 404 ?
      'Funkcja wysyłki jest niedostępna (404).' :
      'Nie udało się potwierdzić wysyłki. Sprawdź historię lub spróbuj ponownie.');
     feedback.set(event, message);
     if (control) control.message.textContent = message;
    }
   }
   if (!visible() || !panel.open) return;
   const params = {p_order_id:orderId};
   const [messages, deliveries] = await Promise.all([
    request('/rest/v1/rpc/drop_communication_previews','POST',params),
    request('/rest/v1/rpc/drop_order_mail_history_with_delivery','POST',params)
   ]);
   if (!visible() || !panel.open) return;
   const expanded = new Set([...root.querySelectorAll('details[data-event][open]')].map(item => item.dataset.event));
   const previewsOpen = new Set([...root.querySelectorAll('details[data-html-preview][open]')].map(item => item.dataset.htmlPreview));
   root.replaceChildren();
   sendControls.clear();
   let pending = false;
   for (const message of messages) {
    const row = document.createElement('details');
    row.open = expanded.has(message.event);
    row.dataset.event = message.event;
    const delivery = deliveries.find(item => item.event === message.event);
    const heading = document.createElement('summary');
    heading.textContent = (window.DropMail22.events[message.event]?.[0] || message.event) +
     (delivery ? ' · ' + (delivery.delivery_state === 'delivered' || delivery.delivery_state === 'failed'
      ? window.dropMailDeliveryLabel(delivery) : states[delivery.status]) : '');
    const meta = document.createElement('p');
    meta.textContent = 'Zapisano w trybie testowym · ' + formatDate(message.created_at);
    const sender = document.createElement('p');
    sender.textContent = 'Nadawca: ' + message.sender_name;
    const recipient = document.createElement('p');
    recipient.textContent = 'Odbiorca podglądu: ' + (message.recipient_email || 'Brak adresu e-mail');
    const subject = document.createElement('p');
    const content = message.template_data ? window.DropMail22.render(message.template_data) : null;
    subject.textContent = 'Temat: ' + (content?.subject || message.subject);
    const body = document.createElement('div');
    body.className = 'mail-body';
    body.textContent = content?.text || message.body;
    row.append(heading,meta,sender,recipient,subject,body);
    if (content) {
     const preview = document.createElement('details'), label = document.createElement('summary');
     label.textContent = 'Podgląd HTML 2.2';
     preview.dataset.htmlPreview = message.event;
     const frame = document.createElement('iframe');
     frame.className = 'mail-preview-frame';
     frame.title = 'Podgląd wiadomości';
     frame.setAttribute('sandbox','');
     frame.referrerPolicy = 'no-referrer';
     preview.ontoggle = () => {
      if (preview.open && !frame.hasAttribute('srcdoc')) window.showDropMailPreview(frame,message.template_data);
     };
     preview.append(label,frame);
     preview.open = previewsOpen.has(message.event);
     row.append(preview);
    }

    if (delivery) {
     const info = document.createElement('p');
     info.textContent = states[delivery.status] + ' · ' + delivery.recipient + ' · ' +
      formatDate(delivery.sent_at || delivery.queued_at);
     row.append(info);
     if(delivery.status === 'sent') {
      const deliveryInfo = document.createElement('p');
      deliveryInfo.textContent = window.dropMailDeliveryLabel(delivery) +
       (delivery.delivered_at ? ' · ' + formatDate(delivery.delivered_at) : '') +
       (delivery.delivery_state === 'failed' && delivery.delivery_event ? ' · ' + delivery.delivery_event : '');
      row.append(deliveryInfo);
     }
     if (delivery.attempts.length) {
      const history = document.createElement('ol');
      for (const attempt of delivery.attempts) {
       const item = document.createElement('li');
       const error = mailErrors[attempt.error_code] || attempt.error_code;
       item.textContent = formatDate(attempt.started_at) + ' · ' + states[attempt.outcome] +
        (error ? ' · ' + error : '');
       history.append(item);
      }
      row.append(history);
     }
     if (delivery.next_check_at || delivery.delivery_state === 'pending') pending = true;
    }
    const canRetry = delivery?.can_retry === true;
    if (!delivery || canRetry) {
     const sendButton = document.createElement('button');
     const label = canRetry ? 'Ponów wysyłkę testową' : 'Wyślij testowo';
     sendButton.type = 'button';
     sendButton.textContent = label;
     sendButton.onclick = () => update(message.event, canRetry ? 'retry' : 'enqueue');
     const sendMessage = document.createElement('p');
     sendMessage.setAttribute('role', 'status');
     sendMessage.textContent = feedback.get(message.event) || '';
     sendControls.set(message.event, {button:sendButton, message:sendMessage, label});
     row.append(sendButton,sendMessage);
    }
    root.append(row);
   }
   status.textContent = messages.length ? '' : 'Brak zapisanych wiadomości dla tego zamówienia.';
   if (pending) orderMailTimer = setTimeout(() => update(),20000);
  } catch (error) {
   if (visible() && !sessionExpired(error)) {
    status.textContent = 'Nie udało się pobrać wiadomości.';
    if (control && !requestFailed) control.message.textContent = 'Sprawdź wynik przyciskiem „Odśwież wiadomości”.';
   }
  } finally {
   busy = false;
   if (visible()) {
    refresh.disabled = false;
    for (const {button,label} of sendControls.values()) {
     button.disabled = false;
     button.textContent = label;
    }
   }
  }
 }
 panel.ontoggle = () => panel.open ? update() : clearTimeout(orderMailTimer);
 refresh.onclick = () => update();
 panel.open = startOpen;
}

async function details(order, feedback = '') {
 const g = generation, detailId = ++detailGeneration, dialog = $('details');
 const mailWasOpen = dialog.open && dialog.dataset.orderId === order.id && $('orderMail').open;
 dialog.dataset.orderId = order.id;
 clearOrderMail();
 clearOrderStoreSettings();
 const visible = () => g === generation && detailId === detailGeneration && token && dialog.open;
 const statusForm = $('fulfillmentForm'), select = $('nextStatus'), save = $('saveStatus');
 const summary = [storeName(order.store_id),labels[order.fulfillment_status],labels[order.payment_status]];
 if (order.source_order_number) summary.push('Numer źródłowy '+order.source_order_number);
 if (order.checkout_delivery && !order.checkout_payment_method) summary.push(deliveryLabels[order.checkout_delivery]);
 if (order.checkout_payment_method) {
  summary.push(deliveryLabels[order.checkout_delivery], paymentLabels[order.checkout_payment_method],
   'Dostawa ' + money(order.shipping_grosz), 'Opłata ' + money(order.fee_grosz),
   'Rabat ' + money(order.discount_grosz));
 }
 $('detailTitle').textContent = 'Zamówienie ' + (order.order_number || order.id);
 $('detailSummary').textContent = summary.join(' · ');
 $('detailItems').textContent = 'Pobieranie pozycji…';
 $('detailHistory').replaceChildren();
 $('detailMessage').textContent = feedback || 'Pobieranie historii…';
 statusForm.hidden = true;
 $('orderOperations').replaceChildren();
 $('shippingDetails').hidden = true;
 $('dispatchReadiness').hidden = true;
 $('dispatchReadiness').textContent = '';
 clearRecipient();
 const setBusy = busy => { save.disabled = $('saveShipping').disabled = busy; };
 const reload = async message => {
  const [updated] = await Promise.all([getOrder(order.id),load()]);
  if (message && visible()) dashboard.refresh();
  if (visible()) {
   if (updated) await details(updated,message);
   else dialog.close();
  }
 };
 if (!dialog.open) dialog.showModal();
 bindOrderMail(order.id,visible,mailWasOpen);
 finance.mountOrder(order,visible);

 let blockers;
 try {
  const [items, history, shippingHistory, recipient, operational, readiness, logistics] = await Promise.all([
   request('/rest/v1/order_items?select=name,sku,quantity,unit_grosz&order_id=eq.' + encodeURIComponent(order.id)),
   request('/rest/v1/rpc/drop_get_fulfillment_history', 'POST', { p_order_id: order.id }),
   request('/rest/v1/rpc/drop_get_shipping_history', 'POST', { p_order_id: order.id }),
   request('/rest/v1/rpc/drop_get_delivery_details', 'POST', { p_order_id: order.id }),
   request('/rest/v1/rpc/drop_order_operations', 'POST', { p_order_id: order.id }),
   request('/rest/v1/rpc/drop_shipping_readiness', 'POST', { p_order_id: order.id }),
   request('/rest/v1/rpc/drop_order_logistics', 'POST', { p_order_id: order.id })
  ]);
  if (!visible()) return;
  $('detailItems').replaceChildren();
  for (const item of items) {
   const line = document.createElement('p');
   line.textContent = item.name + ' · ' + item.quantity + ' × ' + money(item.unit_grosz);
   $('detailItems').append(line);
  }
  if (!items.length) $('detailItems').textContent = 'Brak pozycji.';
  for (const entry of history) {
   const line = document.createElement('li');
   line.textContent = new Date(entry.changed_at).toLocaleString('pl-PL') + ' · ' +
    (labels[entry.old_status] || entry.old_status) + ' → ' +
    (labels[entry.new_status] || entry.new_status) + ' · ' + entry.actor_id;
   $('detailHistory').append(line);
  }
  if (!history.length) {
   const line = document.createElement('li');
   line.textContent = 'Brak zmian statusu.';
   $('detailHistory').append(line);
  }
  blockers = readiness;
  showReadiness(order, blockers);
  showShipping(order, shippingHistory, logistics, visible, reload, setBusy);
  showRecipient(order, recipient, items, visible);
  operations.showOrder(order,operational,visible);
  $('detailMessage').textContent = feedback;
 } catch (error) {
  if (!visible()) return;
  if (error.status === 401 || error.status === 403) {
   clear();
   msg('Sesja wygasła lub brak dostępu. Zaloguj się ponownie.');
   return;
  }
  $('detailItems').replaceChildren();
  $('detailMessage').textContent = 'Nie udało się pobrać szczegółów lub historii.';
  return;
 }

 const statuses = nextStatuses(order, blockers);
 select.replaceChildren(new Option('Wybierz status', ''));
 for (const status of statuses) select.add(new Option(labels[status], status));
 select.disabled = false;
 setBusy(false);
 statusForm.hidden = !statuses.length;
 statusForm.onsubmit = async event => {
  event.preventDefault();
  if (save.disabled || !statuses.includes(select.value) || !visible()) return;
  const next = select.value;
  select.disabled = true;
  setBusy(true);
  $('detailMessage').textContent = 'Zapisywanie statusu…';
  let saved = false;
  try {
   await request('/rest/v1/rpc/drop_update_fulfillment', 'POST', { p_order_id: order.id, p_status: next });
   saved = true;
   if (g === generation) queue.refresh();
   await reload('Zapisano status.');
   operations.refresh(order.store_id);
  } catch (error) {
   if (!visible() || sessionExpired(error)) return;
   if (error.status === 409 && !saved) {
    queue.refresh();
    try {
     await reload('Zamówienie zmieniło się. Sprawdź aktualną gotowość do wysyłki.');
     return;
    } catch (reloadError) {
     if (!visible() || sessionExpired(reloadError)) return;
    }
   }
   $('detailMessage').textContent = saved ? 'Zapisano status. Odśwież listę, aby zobaczyć zmianę.' :
    'Statusu nie zapisano. Odśwież dane zamówienia.';
   statusForm.hidden = true;
   $('shippingForm').hidden = true;
  }
 };
}

function filterChanged() {
 clearTimeout(filterTimer);
 listRequest++;
 pageCursors = [null];
 $('previousPage').disabled = $('nextPage').disabled = true;
 filterTimer = setTimeout(refreshList,200);
}
for (const id of ['storeFilter','statusFilter','searchOrder']) $(id).addEventListener('input',filterChanged);
$('previousPage').onclick = () => {
 if (pageCursors.length <= 1) return;
 pageCursors.pop();
 $('previousPage').disabled = $('nextPage').disabled = true;
 refreshList();
};
$('nextPage').onclick = () => {
 if (!current.length) return;
 pageCursors.push(current.at(-1));
 $('previousPage').disabled = $('nextPage').disabled = true;
 refreshList();
};
$('details').addEventListener('close', () => {
 if ($('details').open) return;
 clearRecipient();
 clearOrderMail();
 clearOrderStoreSettings();
 $('orderOperations').replaceChildren();
});
$('closeDetails')?.addEventListener('click',()=>$('details').close());
function loginFailure(text) {
 const alert = $('loginFailure');
 alert.textContent = text;
 alert.hidden = !text;
}

function setPasswordVisible(visible) {
 $('password').type = visible ? 'text' : 'password';
 const toggle = $('togglePassword');
 toggle.textContent = visible ? 'Ukryj' : 'Pokaż';
 toggle.setAttribute('aria-label',visible ? 'Ukryj hasło' : 'Pokaż hasło');
 toggle.setAttribute('aria-pressed',String(visible));
}

$('togglePassword').onclick = () => setPasswordVisible($('password').type === 'password');
$('login').hidden = false;
msg('Zaloguj się na konto administratora.');
$('form').addEventListener('submit',async event => {
 event.preventDefault();
 const submit = $('submit');
 if (submit.disabled) return;
 const credentials = {email:$('email').value.trim(),password:$('password').value};
 submit.disabled = true;
 loginFailure('');
 setPasswordVisible(false);
 const session = ++generation;
 let stage = 'credentials';
 try {
  const auth = await request('/auth/v1/token?grant_type=password','POST',credentials,null);
  if (session !== generation) return;
  if (!auth.access_token) throw new Error('Missing access token');
  token = auth.access_token;
  stage = 'panel';
  const allowed = await request('/rest/v1/rpc/drop_is_admin','POST',{});
  if (session !== generation) return;
  if (allowed !== true) {
   clear();
   loginFailure('Konto nie ma uprawnień administratora.');
   return;
  }
  await Promise.all([loadStores(),load()]);
  if (session !== generation) return;
  $('login').hidden = true;
  window.DropAdminShell.signIn(auth.user?.email);
  navigate('dashboard');
  communication.start();
  msg('');
 } catch (error) {
  if (session !== generation) return;
  clear();
  if (stage === 'credentials' && error.code === 'invalid_credentials') {
   loginFailure('Nieprawidłowy e-mail lub hasło. Wpisz dane do Drop Admin i sprawdź hasło przyciskiem „Pokaż”.');
  } else if (stage === 'credentials' && error.status === 429) {
   loginFailure('Za dużo prób logowania. Odczekaj chwilę i spróbuj ponownie.');
  } else if (stage === 'panel') {
   loginFailure('Hasło zostało przyjęte, ale nie udało się otworzyć panelu. Spróbuj ponownie.');
  } else {
   loginFailure('Nie udało się połączyć z usługą logowania. Sprawdź połączenie i spróbuj ponownie.');
  }
 } finally {
  $('password').value = '';
  setPasswordVisible(false);
  submit.disabled = false;
 }
});
$('refresh').onclick = () => {
 refreshList();
 operations.refresh();
 queue.refresh();
};
$('logout').onclick=async()=>{const old=token;clear();msg('Wylogowano lokalnie.');try{if(old)await request('/auth/v1/logout?scope=local','POST',undefined,old)}catch{}};
})();
