(function () {
 'use strict';

 const get = id => document.getElementById(id);
 const text = (value, tag = 'p') => {
  const element = document.createElement(tag);
  element.textContent = value;
  return element;
 };
 const date = value => new Date(value).toLocaleString('pl-PL');
 const caseLabels = {open:'Zgłoszona',review:'W trakcie rozpatrywania',accepted:'Uznana',rejected:'Odrzucona',closed:'Zamknięta'};
 const caseKinds = {return:'Zwrot',complaint:'Reklamacja'};
 const nextCase = {open:['review'],review:['accepted','rejected'],accepted:['closed'],rejected:['closed']};

 function section(parent, title) {
  const group = document.createElement('details');
  group.append(text(title,'summary'));
  parent.append(group);
  return group;
 }

 function entry(parent, ...lines) {
  const element = document.createElement('div');
  element.className = 'operation-entry';
  element.append(...lines.filter(Boolean).map(line => text(line)));
  parent.append(element);
  return element;
 }

 function input(name, label, options = {}) {
  const control = document.createElement(options.multiline ? 'textarea' : 'input');
  Object.assign(control,{name,required:true},options);
  const wrapper = text(label,'label');
  wrapper.append(control);
  return wrapper;
 }

 function select(name, label, choices, optional = false) {
  const control = document.createElement('select');
  control.name = name;
  control.required = !optional;
  control.add(new Option(optional ? 'Brak' : 'Wybierz',''));
  for (const [value, title] of choices) control.add(new Option(title,value));
  const wrapper = text(label,'label');
  wrapper.append(control);
  return wrapper;
 }

 function button(label) {
  const element = text(label,'button');
  element.type = 'button';
  return element;
 }

 window.createDropAdminOperations = ({ request, labels, sessionExpired, onCaseChanged, openFinance }) => {
  let version = 0;
  const storeField = get('operationsStore');
  const rpc = (name, body) => request('/rest/v1/rpc/'+name,'POST',body);
  const feedback = error => ({
   404:'Rekord jest już niedostępny.',
   409:'Dane się zmieniły lub wpis o tej nazwie już istnieje. Odśwież panel.',
   422:'Sprawdź wprowadzone dane.'
  })[error.status] || 'Nie udało się potwierdzić zapisu. Odśwież dane przed ponowną próbą.';

  function form(parent, title, fields, submit, visible) {
   const element = document.createElement('form');
   const save = button(title), status = text('');
   save.type = 'submit';
   status.setAttribute('role','status');
   element.append(...fields,save,status);
   parent.append(element);
   let attempt;
   element.onsubmit = async event => {
    event.preventDefault();
    if (save.disabled || !visible()) return;
    save.disabled = true;
    status.textContent = 'Zapisywanie…';
    try {
     const values = Object.fromEntries(new FormData(element));
     const signature = JSON.stringify(values);
     if (attempt?.signature !== signature) attempt = {signature,id:crypto.randomUUID()};
     await submit({...values,id:attempt.id});
     attempt = undefined;
    } catch (error) {
     if (visible() && !sessionExpired(error)) status.textContent = feedback(error);
    } finally {
     save.disabled = false;
    }
   };
  }

  function showOrder(order, data, visible) {
   const root = get('orderOperations');
   const opened = new Set([...root.querySelectorAll('details[open] > summary')].map(node => node.textContent));
   root.replaceChildren();
   const orderArgs = {order_id:order.id};

   async function save(action, values) {
    await rpc('drop_save_operation',{p_action:action,p_data:{...orderArgs,...values}});
    if (action === 'case_open' || action === 'case_status') onCaseChanged();
    if (!visible()) return;
    try {
     const updated = await rpc('drop_order_operations',{p_order_id:order.id});
     if (visible()) showOrder(order,updated,visible);
    } catch (error) {
     if (visible() && !sessionExpired(error)) get('detailMessage').textContent =
      'Zapisano wpis. Otwórz ponownie szczegóły, aby zobaczyć wynik.';
     return;
    }
    if (visible()) {
     get('detailMessage').textContent = 'Zapisano wpis.';
     refresh(order.store_id);
    }
   }

   const notes = section(root,'Notatki do zamówienia');
   for (const note of data.notes) entry(notes,date(note.created_at)+' · '+note.actor_id,note.body);
   form(notes,'Dodaj notatkę',[input('body','Notatka',{multiline:true,maxLength:1000,rows:3})],
    values => save('note',values),visible);

   const cases = section(root,'Zwroty i reklamacje');
   if (['shipped','delivered'].includes(order.fulfillment_status)) {
    form(cases,'Zarejestruj zgłoszenie',[
     select('kind','Rodzaj zgłoszenia',Object.entries(caseKinds)),
     input('body','Powód',{multiline:true,maxLength:1000,rows:3})],
    values => save('case_open',values),visible);
   } else {
    cases.append(text('Rejestracja zgłoszenia jest dostępna po wysłaniu zamówienia.'));
   }
   for (const item of data.cases) {
    const row = entry(cases,caseKinds[item.kind]+' · '+caseLabels[item.status]+' · '+date(item.created_at),
     item.reason,item.resolution && 'Decyzja: '+item.resolution);
    for (const event of item.history) {
     entry(row,date(event.created_at)+' · '+caseLabels[event.old_status]+' → '+caseLabels[event.new_status],
      event.resolution,'Operator: '+event.actor_id);
    }
    if (nextCase[item.status]) {
     const fields = [select('status','Zmień status',nextCase[item.status].map(status => [status,caseLabels[status]]))];
     if (item.status === 'review') fields.push(input('body','Uzasadnienie decyzji',{multiline:true,maxLength:1000,rows:2}));
     form(row,'Zapisz zmianę',fields,values => save('case_status',{...values,id:item.id}),visible);
    }
   }

   for (const group of root.querySelectorAll('details')) group.open = opened.has(group.firstChild.textContent);
  }

  function showStore(data, settings, store, visible) {
   const root = get('storeOperations');
   const opened = new Set([...root.querySelectorAll('details[open] > summary')].map(node => node.textContent));
   root.replaceChildren();
   async function save(action, values) {
    await rpc('drop_save_operation',{p_action:action,p_data:{store_id:store,...values}});
    if (visible()) await refresh(store,'Zapisano.');
   }

   const fulfillment = section(root,'Ustawienia realizacji');
   fulfillment.dataset.operation='settings';
   if (settings) {
    fulfillment.append(text('Domyślna trasa dotyczy nowych zamówień. Możesz ją zmienić w szczegółach zamówienia.'));
    const source = select('shipping_source','Domyślny sposób realizacji',
     [['self','Wysyłam samodzielnie'],['supplier','Dostawca w moim imieniu']],true);
    const defaultSupplier = select('default_supplier_id','Domyślny dostawca',
     data.suppliers.map(supplier => [supplier.id,supplier.name]),true);
    const sourceField = source.querySelector('select'), supplierField = defaultSupplier.querySelector('select');
    sourceField.value = settings.shipping_source || '';
    supplierField.value = settings.default_supplier_id || '';
    const updateSupplier = () => {
     defaultSupplier.hidden = supplierField.disabled = sourceField.value !== 'supplier';
    };
    sourceField.onchange = updateSupplier;
    updateSupplier();
    form(fulfillment,'Zapisz ustawienia realizacji',[
     source,defaultSupplier,
     input('carrier','Domyślny przewoźnik',{required:false,maxLength:60,value:settings.carrier || ''}),
     input('dispatch_target_hours','Termin nadania (godziny)',{type:'number',min:1,max:720,
      value:settings.dispatch_target_hours ?? 48}),
     input('sender_address','Adres nadawcy',{required:false,multiline:true,rows:3,maxLength:500,
      value:settings.sender_address || ''}),
     input('return_address','Adres zwrotów',{required:false,multiline:true,rows:3,maxLength:500,
      value:settings.return_address || ''}),
     input('support_email','E-mail obsługi sklepu',{required:false,type:'email',maxLength:254,
      value:settings.support_email || ''})
    ],async values => {
     await rpc('drop_save_store_logistics',{
      p_store_id:store,p_revision:settings.revision,p_source:values.shipping_source,
      p_carrier:values.carrier,p_sender_address:values.sender_address,
      p_return_address:values.return_address,p_support_email:values.support_email,
      p_default_supplier_id:values.default_supplier_id || null,
      p_dispatch_target_hours:Number(values.dispatch_target_hours)
     });
     onCaseChanged();
     if (visible()) await refresh(store,'Zapisano ustawienia realizacji.');
    },visible);
   } else {
    fulfillment.append(text('Ustawienia są niedostępne. Odśwież panel.'));
   }

   const suppliers = section(root,'Dostawcy');
   suppliers.dataset.operation='suppliers';
   for (const supplier of data.suppliers) entry(suppliers,supplier.name,supplier.contact);
   form(suppliers,'Dodaj dostawcę',[input('name','Nazwa',{maxLength:120}),
    input('contact','Kontakt',{required:false,maxLength:200})],values => save('supplier',values),visible);

   const inventory = section(root,'Magazyn');
   inventory.dataset.operation='inventory';
   const supplierChoices = data.suppliers.map(supplier => [supplier.id,supplier.name]);
   for (const item of data.inventory) {
    const row = entry(inventory,item.sku+' · '+item.name+' · stan '+item.available+
     ' · próg '+item.threshold+(item.available<=item.threshold ? ' · niski stan' : ''),
    data.suppliers.find(supplier => supplier.id === item.supplier_id)?.name);
    const edit = button('Uzupełnij formularz SKU');
    edit.onclick = () => {
     const controls = get('inventoryFields').elements;
     controls.sku.value = item.sku;
     controls.name.value = item.name;
     controls.threshold.value = item.threshold;
     controls.supplier_id.value = item.supplier_id || '';
     controls.name.focus();
    };
    row.append(edit);
   }
   form(inventory,'Zapisz SKU',[input('sku','SKU',{maxLength:80}),input('name','Nazwa produktu',{maxLength:120}),
    select('supplier_id','Dostawca',supplierChoices,true),
    input('threshold','Próg niskiego stanu',{type:'number',min:0,max:1000000,value:0})],
   ({supplier_id,...values}) => save('inventory',{...values,supplier_id:supplier_id||null}),visible);
   inventory.lastElementChild.id = 'inventoryFields';
   if (data.inventory.length) {
    form(inventory,'Zapisz ruch',[select('sku','SKU',data.inventory.map(item => [item.sku,item.sku+' · '+item.name])),
     input('delta','Zmiana stanu, np. 5 lub -2',{type:'number',min:-1000000,max:1000000}),
     input('body','Powód ruchu',{maxLength:300})],values => save('stock',values),visible);
   }
   inventory.append(text('Ostatnie ruchy magazynowe','h3'));
   for (const movement of data.movements) entry(inventory,date(movement.created_at)+' · '+movement.sku+
    ' · zmiana '+movement.delta+' · saldo '+movement.balance,movement.reason);

   const finance = button('Centrum finansowe tego sklepu');
   finance.onclick = () => openFinance(store);
   root.append(finance);

   const alerts = section(root,'Powiadomienia wewnętrzne');
   const unread = data.notifications.filter(item => !item.read).length;
   if (unread) alerts.firstChild.append(text(' ('+unread+')','span'));
   for (const item of data.notifications) {
    const title = item.kind === 'stock' ? 'Niski stan · '+item.detail : item.kind === 'order'
     ? 'Zamówienie · '+labels[item.detail] : caseKinds[item.kind]+' · '+caseLabels[item.detail];
    const row = entry(alerts,title,date(item.created_at),item.order_id,item.read ? 'Przeczytane' : '');
    if (!item.read) {
     const read = button('Oznacz jako przeczytane');
     read.onclick = async () => {
      if (!visible()) return;
      read.disabled = true;
      try { await save('notification_read',{notification_id:item.id}); }
      catch (error) {
       if (visible() && !sessionExpired(error)) get('operationsMessage').textContent = feedback(error);
      } finally { read.disabled = false; }
     };
     row.append(read);
    }
   }
   if (!data.notifications.length) alerts.append(text('Brak powiadomień.'));
   for (const group of root.querySelectorAll('details')) {
    group.open = Boolean(group.dataset.operation && group.dataset.operation===root.dataset.focus) ||
     opened.has(group.firstChild.textContent) ||
     (group === alerts && [...opened].some(title => title.startsWith('Powiadomienia wewnętrzne')));
   }
  }

  async function refresh(store = storeField.value, message = '') {
   if (!store || store !== storeField.value) return;
   const active = ++version;
   const visible = () => active === version && storeField.value === store;
   get('operationsMessage').textContent = 'Pobieranie operacji sklepu…';
   try {
    const [data,settings] = await Promise.all([
     rpc('drop_store_operations',{p_store_id:store}),
     rpc('drop_store_fulfillment_settings',{p_store_id:store}).catch(() => null)
    ]);
    if (visible()) {
     showStore(data,settings,store,visible);
     get('operationsMessage').textContent = message;
    }
   } catch (error) {
    if (visible() && !sessionExpired(error)) get('operationsMessage').textContent = message
     ? 'Zapisano. Odśwież dane, aby zobaczyć zmianę.' : 'Nie udało się pobrać operacji sklepu.';
   }
  }

  storeField.onchange = () => {
   get('storeOperations').replaceChildren();
   refresh();
  };
  return {
   showOrder,refresh,
   focus(section) {
    const root=get('storeOperations');
    root.dataset.focus=section || '';
    const target=[...root.children].find(item=>item.dataset.operation===section);
    if (target) target.open=true;
   },
   setStores(stores) {
    storeField.replaceChildren(...stores.map(store => new Option(store.name,store.id)));
    refresh();
   },
   clear() {
    version++;
    get('operations').hidden = true;
    get('operationsMessage').textContent = '';
    get('storeOperations').replaceChildren();
    storeField.replaceChildren();
   }
  };
 };
})();
