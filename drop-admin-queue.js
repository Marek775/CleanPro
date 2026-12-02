(function () {
 'use strict';

 const pageSize = 15;
 const titles = {
  overdue: 'Opóźnione wysyłki',
  new: 'Nowe zamówienia',
  shipping: 'Wysyłka zablokowana',
  ready: 'Gotowe do wysyłki',
  cases: 'Zwroty i reklamacje do obsłużenia'
 };
 window.createDropAdminQueue = ({ request, storeName, openOrder, sessionExpired, shippingBlockerText, onSummary }) => {
  const store = document.getElementById('queueStore');
  const groups = document.getElementById('queueGroups');
  const message = document.getElementById('queueMessage');
  const refreshButton = document.getElementById('queueRefresh');
  const pages = {overdue:0,new:0,shipping:0,ready:0,cases:0};
  const sections = new Map();
  let active = false, version = 0;

  function element(tag, text = '') {
   const node = document.createElement(tag);
   node.textContent = text;
   return node;
  }

  function button(text, action) {
   const node = element('button',text);
   node.type = 'button';
   node.onclick = action;
   return node;
  }

  function render(group) {
   const {kind,total,orders} = group;
   const {heading,body} = sections.get(kind);
   heading.textContent = titles[kind] + ' (' + total + ')';
   body.replaceChildren();
   if (!total) {
    body.append(element('p','Brak spraw w tej kolejce.'));
    return;
   }
   for (const item of orders) {
    const row = element('div');
    row.className = 'operation-entry queue-entry';
    const context = element('div');
    const since = new Date(item.since).toLocaleString('pl-PL');
    const route = {self:'Wysyłka własna',supplier:'Wysyłka przez dostawcę'}[item.shipping_source];
    context.append(element('p',[storeName(item.store_id),route,(kind === 'overdue' ? 'Termin: ' : '') + since]
     .filter(Boolean).join(' · ')),element('code',item.order_number || item.order_id));
    if (item.missing?.length) context.append(element('p',shippingBlockerText(item.missing)));
    if (kind === 'cases') context.append(element('p','Niezamknięte zgłoszenia: '+item.open_cases));
    const open = button('Otwórz zamówienie',async () => {
     const ticket = version;
     open.disabled = true;
     try {
      await openOrder(item.order_id);
     } catch (error) {
      if (active && ticket === version && !sessionExpired(error)) message.textContent =
       'Nie udało się otworzyć zamówienia. Odśwież kolejkę.';
     } finally {
      open.disabled = false;
     }
    });
    open.setAttribute('aria-label','Otwórz zamówienie '+(item.order_number || item.order_id));
    row.append(context,open);
    body.append(row);
   }
   if (total <= pageSize) return;
   const pagination = element('div');
   pagination.className = 'queue-pagination';
   const changePage = offset => {
    pages[kind] += offset;
    refresh();
   };
   const previous = button('Poprzednia',() => changePage(-1));
   const next = button('Następna',() => changePage(1));
   previous.disabled = pages[kind] === 0;
   next.disabled = (pages[kind]+1)*pageSize >= total;
   pagination.append(previous,element('span','Strona '+(pages[kind]+1)+' z '+Math.ceil(total/pageSize)),next);
   body.append(pagination);
  }

  async function refresh() {
   if (!active) return;
   const ticket = ++version;
   refreshButton.disabled = true;
   groups.inert = true;
   message.textContent = 'Pobieranie kolejki…';
   try {
    const scope = store.value;
    const data = await request('/rest/v1/rpc/drop_logistics_work_queue','POST',{
     p_store_id:scope || null,p_new_page:pages.new,p_shipping_page:pages.shipping,
     p_ready_page:pages.ready,p_cases_page:pages.cases,p_overdue_page:pages.overdue
    });
    if (ticket !== version) return;
    let pageChanged = false;
    for (const {kind,total} of data) {
     const last = Math.max(0,Math.ceil(total/pageSize)-1);
     if (pages[kind] > last) {
      pages[kind] = last;
      pageChanged = true;
     }
    }
    if (pageChanged) return refresh();
    for (const group of data) render(group);
    onSummary?.(data,scope);
    message.textContent = data.some(group => group.total) ? '' : 'Brak zamówień do obsłużenia.';
   } catch (error) {
    if (ticket !== version || sessionExpired(error)) return;
    for (const {body} of sections.values()) body.replaceChildren();
    for (const [kind,{heading}] of sections) heading.textContent = titles[kind];
    message.textContent = 'Nie udało się pobrać kolejki. Spróbuj odświeżyć.';
   } finally {
    if (ticket === version) {
     refreshButton.disabled = false;
     groups.inert = false;
    }
   }
  }

  function resetPages() {
   for (const kind of Object.keys(pages)) pages[kind] = 0;
  }

  refreshButton.onclick = refresh;
  store.onchange = () => {
   resetPages();
   refresh();
  };
  return {
   refresh,
   focus(kind) {
    groups.dataset.focus=kind || '';
    if (kind) sections.get(kind).heading.parentElement.open=true;
   },
   setStores(stores) {
    active = true;
    store.replaceChildren(new Option('Wszystkie',''),...stores.map(item => new Option(item.name,item.id)));
    for (const [kind,title] of Object.entries(titles)) {
     const section = element('details');
     section.dataset.queueGroup=kind;
     const heading = element('summary',title);
     const body = element('div');
     section.open = kind === 'new' || kind === 'overdue';
     section.append(heading,body);
     groups.append(section);
     sections.set(kind,{heading,body});
    }
    refresh();
   },
   clear() {
    active = false;
    version++;
    resetPages();
    sections.clear();
    groups.replaceChildren();
    groups.inert = false;
    refreshButton.disabled = false;
    store.replaceChildren(new Option('Wszystkie',''));
    message.textContent = '';
   }
  };
 };
})();
