(function (root) {
 'use strict';

 const labels = {
  product:'Zakup towaru',delivery:'Dostawa',packaging:'Pakowanie',payment_fee:'Prowizja płatnicza',
  advertising:'Reklama',refund:'Zwrot odnotowany',receipt:'Wpływ odnotowany',complaint:'Reklamacja',
  subscription:'Abonament',other:'Inne'
 };
 const policies = [['receipt','Po pełnym wpływie'],['shipped','Po nadaniu'],['delivered','Po dostarczeniu']];
 const qualities = [['actual','Rzeczywisty'],['estimated','Szacowany']];
 const gapNames = {
  product_missing:'Brak kosztu towaru',duplicate_product:'Koszt towaru zapisany na dwóch poziomach',
  cost_vat:'Brak VAT kosztu',sales_vat:'Brak VAT sprzedaży',estimated:'Pozycje szacowane',
  receipt_missing:'Brak potwierdzenia wpływu',refund_missing:'Brak potwierdzenia pełnego zwrotu',
  review_missing:'Rozliczenie wymaga sprawdzenia'
 };
 const pageSize = 100;
 const today = () => new Intl.DateTimeFormat('sv-SE',{timeZone:'Europe/Warsaw'}).format(new Date());

 function minor(value, optional = false) {
  const clean = String(value ?? '').trim();
  if (!clean && optional) return null;
  if (!/^\d{1,8}(?:[.,]\d{1,2})?$/.test(clean)) throw new Error('Wpisz kwotę z dokładnością do dwóch miejsc.');
  const [whole,fraction=''] = clean.replace(',','.').split('.');
  return Number(whole)*100+Number(fraction.padEnd(2,'0'));
 }

 const importHeaders = ['reference','date','kind','gross','vat','certainty','description','order_id','campaign'];
 function parseDelimited(text, delimiter) {
  const records = [];
  let row = [], cell = '', quoted = false, closed = false;
  function pushCell() {
   row.push(cell);
   cell = '';
   closed = false;
  }
  for (let i=0;i<text.length;i++) {
   const ch = text[i];
   if (quoted) {
    if (ch !== '"') cell += ch;
    else if (text[i+1] === '"') { cell += '"'; i++; }
    else { quoted = false; closed = true; }
   } else if (ch === delimiter) pushCell();
   else if (ch === '\n' || ch === '\r') {
    pushCell();
    records.push(row);
    row = [];
    if (ch === '\r' && text[i+1] === '\n') i++;
   } else if (closed) throw new Error('Niepoprawne cudzysłowy w pliku CSV.');
   else if (ch === '"') {
    if (cell) throw new Error('Niepoprawne cudzysłowy w pliku CSV.');
    quoted = true;
   } else cell += ch;
  }
  if (quoted) throw new Error('Niedomknięte pole tekstowe CSV.');
  pushCell();
  records.push(row);
  return records.filter(cells => cells.some(value => value.trim()));
 }

 function importRows(text, makeId, defaultDay = today()) {
  const clean = text.replace(/^\uFEFF/,'').trim();
  const header = clean.split(/\r?\n/,1)[0];
  const [columns,...records] = parseDelimited(clean,header.includes(';') ? ';' : ',');
  if (columns?.map(value=>value.trim()).join('|') !== importHeaders.join('|'))
   throw new Error('Nagłówki CSV muszą odpowiadać wzorowi importu.');
  if (records.length < 1 || records.length > 200) throw new Error('Plik powinien zawierać od 1 do 200 wierszy.');
  const seen = new Set();
  return records.map((cells,index) => {
   const [reference,date,kind,gross,vat,certainty,description,orderId,campaign] = cells.map(x=>x.trim());
   const cash = kind === 'receipt' || kind === 'refund';
   if (cells.length !== columns.length || !reference || reference.length>120 || seen.has(reference) ||
    !/^\d{4}-\d{2}-\d{2}$/.test(date) || date>defaultDay || !Object.hasOwn(labels,kind) ||
    !['actual','estimated'].includes(certainty) || !description || description.length>300 ||
    (cash && (!orderId || vat || certainty!=='actual')) ||
    (orderId && !/^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(orderId)) ||
    (campaign && (kind!=='advertising' || campaign.length>100))) {
    throw new Error('Sprawdź dane w wierszu '+(index+2)+'.');
   }
   const grossValue = minor(gross), vatValue = cash ? null : minor(vat);
   if (grossValue>1000000000 || vatValue>grossValue || (cash && grossValue===0))
    throw new Error('Sprawdź kwotę lub VAT w wierszu '+(index+2)+'.');
   seen.add(reference);
   return {id:makeId(),external_ref:reference,incurred_on:date,kind,gross_grosz:grossValue,vat_grosz:vatValue,
    certainty,description,order_id:orderId || null,campaign:campaign || null};
  });
 }

 function csv(rows) {
  return '\uFEFF'+rows.map(row=>row.map(value=>{
   if (typeof value === 'number') return String(value).replace('.',',');
   const str = String(value ?? '');
   const safe = /^[\s\uFEFF]*[=+@-]|^[\t\r\n]/.test(str) ? "'"+str : str;
   return '"'+safe.replaceAll('"','""')+'"';
  }).join(';')).join('\r\n');
 }

 if (typeof module === 'object' && module.exports) {
  module.exports = {minor,importRows,csv};
  return;
 }

 const doc = root.document, $ = id => doc.getElementById(id);
 function node(tag,text,className) {
  const out = doc.createElement(tag);
  if (text != null) out.textContent = text;
  if (className) out.className = className;
  return out;
 }
 function choice(value,label) { return new Option(label,value); }
 function button(text,action) {
  const out=node('button',text);
  out.type='button';
  out.onclick=action;
  return out;
 }
 function dateTime(value) { return value ? new Date(value).toLocaleString('pl-PL') : '—'; }
 const money = n => n == null ? '—' : new Intl.NumberFormat('pl-PL',{style:'currency',currency:'PLN'}).format(n/100);
 const decimal = n => n == null ? '—' : new Intl.NumberFormat('pl-PL',{maximumFractionDigits:2}).format(n);
 const ratio = (value,basis) => value==null || !basis ? null : value/basis*100;
 const percent = n => n == null ? '—' : decimal(n)+'%';
 const formatInput = n => n==null ? '' : (n/100).toFixed(2);
 const display = (row,column) => {
  const value = typeof column.key === 'function' ? column.key(row) : row[column.key];
  return column.format ? column.format(value) : value ?? '—';
 };
 const amount = (label,key,sign = false) => ({label,key,format:money,export:n=>n==null ? null : n/100,sign});
 const integer = (label,key) => ({label,key});
 const gapText = list => list?.length ? list.map(key=>gapNames[key] || key).join(' · ') : 'Sprawdzone';

 function table(parent,columns,rows,actions) {
  if (!rows.length) {
   parent.append(node('p','Brak danych w wybranym zakresie.','fin-note'));
   return;
  }
  const scroll=node('div',null,'scroll'), out=node('table',null,'fin-table');
  scroll.tabIndex=0;
  scroll.setAttribute('aria-label','Przewijana tabela finansowa');
  const thead=node('thead'), tr=node('tr'), body=node('tbody');
  for (const column of columns) {
   const th=node('th',column.label);
   th.scope='col';
   tr.append(th);
  }
  if (actions) tr.append(node('th','Akcje'));
  thead.append(tr);
  for (const row of rows) {
   const line=node('tr');
   for (const col of columns) {
    const cell=node('td',display(row,col),col.wrap ? 'fin-wrap' : null);
    const value=typeof col.key==='function' ? col.key(row) : row[col.key];
    if (col.sign && value) cell.classList.add(value>0 ? 'fin-positive' : 'fin-negative');
    line.append(cell);
   }
   if (actions) {
    const cell=node('td');
    actions(cell,row);
    line.append(cell);
   }
   body.append(line);
  }
  out.append(thead,body);
  scroll.append(out);
  parent.append(scroll);
 }

 function card(label,value,note,sign) {
  const out=node('div',null,'fin-kpi'), metric=node('strong',value);
  if (sign) metric.className=sign>0 ? 'fin-positive' : 'fin-negative';
  out.append(node('span',label),metric);
  if (note) out.append(node('span',note));
  return out;
 }

 function chart(parent,title,rows,estimate = false) {
  const out=node('figure',null,'fin-card fin-chart');
  out.append(node('figcaption',title));
  if (!rows.length) out.append(node('p','Brak danych.','fin-note'));
  const upper=Math.max(1,...rows.map(row=>Math.max(Math.abs(row.value || 0),Math.abs(row.second || 0))));
  for (const {label,value,second} of rows) {
   const row=node('div',null,'fin-chart-row'), track=node('div',null,'fin-track');
   track.setAttribute('aria-hidden','true');
   for (const [index,metric] of [value,second].entries()) {
    if (!metric) continue;
    const bar=node('span',null,index===0 ? 'fin-bar' : estimate ? 'fin-estimate' :
     'fin-bar '+(metric<0 ? 'fin-negative' : 'fin-positive'));
    bar.style.setProperty('--bar',Math.abs(metric)/upper*100+'%');
    track.append(bar);
   }
   row.append(node('span',label),track,node('span',money(value)+(second!=null ? ' / '+money(second) : '')));
   out.append(row);
  }
  parent.append(out);
 }

 function field(name,label,options={}) {
  const {choices,multiline,value='',wide,check,...attrs}=options;
  const wrapper=node('label',null,wide?'fin-form-wide':check?'fin-check':null);
  const control=node(choices ? 'select' : multiline ? 'textarea' : 'input');
  if (choices) control.append(...choices.map(([key,title])=>choice(key,title)));
  Object.assign(control,{name,...attrs,value});
  if (check) Object.assign(control,{type:'checkbox',checked:Boolean(value)});
  if (check) wrapper.append(control,doc.createTextNode(label));
  else wrapper.append(doc.createTextNode(label),control);
  return {wrapper,control};
 }

 function form(title,fields,submit,visible,onError,submitLabel='Zapisz') {
  const box=node('details',null,'fin-fieldset'), out=node('form',null,'fin-form');
  const save=node('button',submitLabel), status=node('p','');
  status.setAttribute('role','status');
  save.type='submit';
  box.append(node('summary',title),out);
  out.append(...fields.map(item=>item.wrapper),save,status);
  let request;
  out.onsubmit=async event=>{
   event.preventDefault();
   if (save.disabled || !visible()) return;
   const values=Object.fromEntries(new FormData(out));
   const signature=JSON.stringify(Object.entries(values).map(([key,value])=>[key,value instanceof File ?
    [value.name,value.size,value.lastModified] : value]));
   if (request?.signature!==signature) request={signature,id:crypto.randomUUID()};
   save.disabled=true;
   status.textContent='Zapisywanie…';
   try {
    await submit(values,request);
    request=null;
    if (visible()) status.textContent='Zapisano.';
   } catch (error) {
    if (visible() && !onError(error)) status.textContent=error.status===409 ? 'Dane zmieniły się lub użyto tej referencji.' :
     error.status===422 ? 'Sprawdź zakres danych, powiązanie ze sklepem i kwoty.' :
     error.status ? 'Zapis niedostępny. Spróbuj ponownie.' : error.message;
   } finally { save.disabled=false; }
  };
  return box;
 }

 function download(name,text) {
  const uri=URL.createObjectURL(new Blob([text],{type:'text/csv;charset=utf-8'}));
  const link=node('a');
  link.href=uri;
  link.download=name;
  doc.body.append(link);
  link.click();
  link.remove();
  setTimeout(()=>URL.revokeObjectURL(uri),1500);
 }

 function createFinance({request,storeName,sessionExpired,openOrder}) {
  const selector=$('financeStore'), content=$('financeContent'), status=$('financeMessage');
  const tabs=[...$('financeTabs').querySelectorAll('button')];
  let stores=[],scope=null,view='overview',page=0,stamp=0,active=false;
  const rpc=(name,body)=>request('/rest/v1/rpc/drop_finance_'+name,'POST',body);
  const write=(action,store,data)=>rpc('write',{p_action:action,p_store:store,p_data:data});
  const read=(kind,pageNum,filters=scope)=>rpc('report',{...filters,p_kind:kind,p_page:pageNum});
  const choiceStores = () => stores.map(store=>[store.id,store.name]);
  const compareStore={label:'Sklep',key:r=>storeName(r.store_id || r.id)};
  const columns = {
   orders:[integer('Zamówienie','order_number'),compareStore,integer('Data','order_day'),
    amount('Zamówienie brutto','ordered'),amount('Wpływy','receipts'),amount('Zwroty','refunds'),
    amount('Przychód brutto','revenue_gross'),amount('VAT','revenue_vat'),amount('Przychód netto','revenue_net'),
    amount('Koszty rzeczywiste netto','known_actual_net'),amount('Szacunki netto','known_estimated_net'),
    amount('Marża produktowa','product_margin',true),amount('Wynik zmienny','contribution',true),
    amount('Alokowana reklama','allocated_ads'),amount('Wynik z alokacją','result',true),
    {...integer('Rozliczenie',r=>gapText(r.gaps)),wrap:true}],
   products:[compareStore,integer('SKU / wariant','sku'),{...integer('Produkt','name'),wrap:true},
    integer('Rozpoznane sztuki',r=>r.sold ?? 0),integer('Zamówienia','orders'),amount('Przychód netto','revenue_net'),
    amount('Marża produktowa','margin',true),{label:'Marża %',key:r=>ratio(r.margin,r.revenue_net),format:percent},
    amount('Wynik zmienny','result',true),integer('Niepełne pozycje','incomplete')],
   stores:[compareStore,integer('Zamówienia','count'),amount('Wartość brutto','ordered'),amount('Wpływy','receipts'),
    amount('Zwroty','refunds'),amount('Przychód brutto','revenue_gross'),amount('VAT','revenue_vat'),
    amount('Przychód netto','revenue_net'),amount('Koszty rzeczywiste netto','actual_costs'),
    amount('Szacunki netto','estimated_costs'),amount('Wynik po kosztach zmiennych','after_ads',true),
    amount('Wstępny wynik operacyjny','operating',true),integer('Niepełne','incomplete')],
   marketing:[compareStore,{...integer('Kampania',r=>r.campaign || 'Bez kampanii'),wrap:true},
    amount('Wydatki netto','spend'),amount('Szacunki netto','estimate'),integer('Konwersje','conversions'),
    amount('Przychód przypisany netto','revenue'),amount('CPA','cpa'),
    {label:'ROAS',key:'roas',format:decimal},amount('Graniczny CPA','break_even_cpa'),
    {label:'Graniczny ROAS',key:'break_even_roas',format:decimal}],
   entries:[integer('Data','incurred_on'),compareStore,integer('Zamówienie','order_number'),
    integer('Rodzaj',r=>labels[r.kind]),amount('Brutto','amount_grosz'),amount('VAT','vat_grosz'),amount('Netto','net_grosz'),
    integer('Pewność',r=>r.certainty==='actual'?'Rzeczywisty':'Szacowany'),integer('Kampania','campaign'),
    {...integer('Opis','description'),wrap:true},integer('Referencja','external_ref'),integer('Administrator','actor_id'),
    {...integer('Stan',r=>r.voided_at ? 'Wycofano · '+r.void_reason : 'Zapisano'),wrap:true},
    integer('Wycofał','voided_by'),integer('Data wycofania',r=>r.voided_at ? dateTime(r.voided_at) : null)]
  };

  function updateScope() {
   scope={p_from:$('financeFrom').value,p_to:$('financeTo').value,p_store:selector.value || null,
    p_sku:$('financeSku').value.trim() || null,p_status:$('financeStatus').value || null};
  }

  function selectTab(next) {
   view=next;
   page=0;
   for (const tab of tabs) tab.setAttribute('aria-pressed',String(tab.dataset.finance===next));
  }
  function showTab(next) {
   selectTab(next);
   refresh();
  }

  function open(store, tab) {
   if (store!==undefined) selector.value=store;
   if (tab) selectTab(tab);
   active=true;
   $('financePanel').hidden=false;
   updateScope();
   refresh();
  }

  function close() {
   active=false;
   stamp++;
   $('financePanel').hidden=true;
   content.replaceChildren();
   status.textContent='';
  }

  function downloadSpec(kind,list) {
   const cols=columns[kind];
   return [cols.map(col=>col.label),...list.map(row=>cols.map(col=>{
    const value=typeof col.key==='function' ? col.key(row) : row[col.key];
    return col.export ? col.export(value) : value;
   }))];
  }

  function exportRows(kind,firstPage,visible) {
   return async event=>{
    const trigger=event.currentTarget, filters={...scope};
    trigger.disabled=true;
    status.textContent='Przygotowywanie CSV…';
    try {
     const records=[...firstPage.rows];
     for (let index=1;index*pageSize<firstPage.total;index++) {
      if (!visible()) return;
      const next=await read(kind,index,filters);
      records.push(...next.rows);
     }
     if (!visible()) return;
     download('drop-'+kind+'-'+filters.p_from+'-'+filters.p_to+'.csv',csv(downloadSpec(kind,records)));
     status.textContent='CSV gotowy do pobrania.';
    } catch (error) {
     if (visible() && !sessionExpired(error)) status.textContent='Nie udało się przygotować pełnego eksportu.';
    } finally { trigger.disabled=false; }
   };
  }

  function overview(parent,data) {
   const t=data.totals, main=node('div',null,'fin-kpis');
   const toolbar=node('div',null,'fin-toolbar');
   toolbar.append(node('h2','Podsumowanie'),button('Eksportuj podsumowanie CSV',()=>{
    const asMajor=value=>value==null ? null : value/100;
    download('drop-podsumowanie-'+scope.p_from+'-'+scope.p_to+'.csv',csv([
     ['Okres od','Okres do','Sklep','SKU','Status'],
     [scope.p_from,scope.p_to,scope.p_store ? storeName(scope.p_store) : 'Wszystkie',scope.p_sku,scope.p_status],
     [],['Wskaźnik','Wartość'],
     ['Liczba zamówień',t.count],['Wartość zamówień brutto (PLN)',asMajor(t.ordered)],
     ['Wpływy w okresie (PLN)',asMajor(t.cash_period)],['Zwroty w okresie (PLN)',asMajor(t.refunds_period)],
     ['Przychód brutto (PLN)',asMajor(t.revenue_gross)],['VAT sprzedaży (PLN)',asMajor(t.revenue_vat)],
     ['Przychód netto (PLN)',asMajor(t.revenue_net)],['Koszty rzeczywiste netto (PLN)',asMajor(t.actual_costs)],
     ['Koszty szacowane netto (PLN)',asMajor(t.estimated_costs)],['Marża produktowa (PLN)',asMajor(t.product_margin)],
     ['Wynik zmienny (PLN)',asMajor(t.after_ads)],['Wynik operacyjny (PLN)',asMajor(t.operating)],
     ['Niepełne zamówienia',t.incomplete],['Zamówienia ze stratą',t.losses],
     [],['Początek tygodnia','Przychód netto (PLN)','Wynik bez kosztów wspólnych (PLN)'],
     ...data.trend.map(row=>[row.week,asMajor(row.net),asMajor(row.contribution)]),
     [],['Rodzaj kosztu','Rzeczywiste netto (PLN)','Szacunki netto (PLN)','Braki'],
     ...data.costs.map(row=>[labels[row.kind],asMajor(row.actual),asMajor(row.estimate),row.unknown])
    ]));
   }));
   parent.append(toolbar);
   main.append(
    card('Wartość zamówień',money(t.ordered),t.count+' zam. · brutto'),
    card('Wpływy potwierdzone',money(t.cash_period),'Wg daty wpływu w rejestrze'),
    card('Zwroty odnotowane',money(t.refunds_period),'Wg daty zwrotu w rejestrze'),
    card('Rozpoznany przychód brutto',money(t.revenue_gross),'VAT '+money(t.revenue_vat)),
    card('Rozpoznany przychód netto',money(t.revenue_net),'Po odnotowanych zwrotach'),
    card('Znane koszty netto',money(t.incomplete && !t.actual_costs ? null : t.actual_costs),'Szacunki netto '+money(t.estimated_costs)),
    card('Marża produktowa',money(t.product_margin),null,t.product_margin),
    card('Wynik po kosztach zmiennych',money(t.after_ads),'Z kosztami zmiennymi całego sklepu',t.after_ads),
    card('Wstępny wynik operacyjny',money(t.operating),'Wg rejestru · przed podatkiem dochodowym',t.operating),
    card('Rentowność operacyjna',percent(ratio(t.operating,t.revenue_net))),
    card('Średni wynik operacyjny',money(t.operating==null || !t.count ? null : t.operating/t.count),'Na zamówienie')
   );
   parent.append(main);
   if (t.incomplete || t.losses || t.revenue_incomplete || t.incomplete_shared) {
    const alert=node('div',null,'fin-alert');
    alert.append(node('strong','Alerty finansowe'),
     node('p',t.incomplete+' zamówień z niepełnym rozliczeniem · '+t.losses+' ze stratą'));
    if (t.incomplete_shared) alert.append(node('p',t.incomplete_shared+' sklepów ze szacunkowymi kosztami wspólnymi lub bez danych VAT.'));
    alert.append(button('Sprawdź zamówienia',()=>showTab('orders')));
    parent.append(alert);
   }
   parent.append(node('p','Przychody i koszty zamówień wg daty złożenia. Koszty sklepu wg daty kosztu. Wynik opiera się na wpisach w rejestrze.','fin-note'));
   if (scope.p_sku || scope.p_status) parent.append(node('p',
    'Wynik operacyjny i koszty wspólne są dostępne dla całego zakresu zamówień sklepu.','fin-note'));
   const charts=node('div',null,'fin-charts');
   chart(charts,'Tygodnie · przychód netto / wynik bez kosztów wspólnych',
    data.trend.slice(-16).map(row=>({label:row.week,value:row.net,second:row.contribution})));
   chart(charts,'Koszty netto · rzeczywiste / szacunki',data.costs.map(row=>({
    label:labels[row.kind]+(row.unknown ? ' · braki '+row.unknown : ''),value:row.actual,second:row.estimate
   })),true);
   parent.append(charts);
  }

  function costFields(store,orderId) {
   const kind=field('kind','Rodzaj',{choices:Object.entries(labels).filter(([key])=>orderId ? key!=='subscription' : !['receipt','refund'].includes(key))});
   const vat=field('vat','VAT (PLN)',{inputMode:'decimal',required:true});
   const certainty=field('certainty','Pewność',{choices:qualities});
   const campaign=field('campaign','Kampania',{maxLength:100});
   const sync=()=>{
    const cash=['receipt','refund'].includes(kind.control.value);
    vat.wrapper.hidden=vat.control.disabled=cash;
    certainty.control.disabled=cash;
    campaign.wrapper.hidden=campaign.control.disabled=kind.control.value!=='advertising';
   };
   kind.control.onchange=sync;
   sync();
   return [kind,field('day','Data w rejestrze',{type:'date',required:true,value:today(),max:today()}),
    field('gross','Brutto (PLN)',{inputMode:'decimal',required:true}),vat,certainty,campaign,
    field('external','Referencja dokumentu',{maxLength:120}),
    field('description','Opis',{required:true,maxLength:300,wide:true}),
    ...(store ? [] : [field('store','Sklep',{choices:[['','Wybierz sklep'],...choiceStores()],required:true})])];
  }

  function costForm(store,orderId,reload,visible) {
   const box=form(orderId?'Dodaj pozycję do rozliczenia':'Dodaj koszt sklepu',costFields(store,orderId),async (v,attempt)=>{
    const cash=['receipt','refund'].includes(v.kind), gross=minor(v.gross), vat=cash ? null : minor(v.vat);
    if (vat>gross || gross>1000000000 || (cash && !gross)) throw new Error('Sprawdź kwotę brutto i VAT.');
    await write('entry',store || v.store,{id:attempt.id,order_id:orderId || null,kind:v.kind,incurred_on:v.day,
     gross_grosz:gross,vat_grosz:vat,certainty:cash?'actual':v.certainty,description:v.description,
     external_ref:v.external || null,campaign:v.campaign || null,source:'manual'});
    if (visible()) await reload('Zapisano pozycję.');
   },visible,sessionExpired);
   if (orderId) box.insertBefore(node('p','Wpływy i zwroty są zapisami ewidencyjnymi. Wpisz kwotę po jej potwierdzeniu.','fin-note'),box.lastChild);
   return box;
  }

  function renderLedger(parent,data,visible) {
   const reload=message=>refresh(message);
   if (scope.p_store) parent.append(node('p','Rejestr dla sklepu '+storeName(scope.p_store),'fin-note'));
   parent.append(costForm(scope.p_store,null,reload,visible));
   const importFields=[...(scope.p_store ? [] : [
    field('store','Sklep',{choices:[['','Wybierz sklep'],...choiceStores()],required:true})]),
    field('file','Plik CSV',{type:'file',accept:'.csv,text/csv',required:true,wide:true})];
   const importer=form('Importuj koszty z CSV',importFields,async v=>{
    const store=scope.p_store || v.store;
    if (v.file.size>512000) throw new Error('Wybierz plik CSV do 500 KB.');
    const text=await v.file.text();
    const rows=importRows(text,()=>crypto.randomUUID());
    if (!visible()) return;
    await rpc('import',{p_store:store,p_rows:rows});
    if (visible()) await reload('Przetworzono '+rows.length+' wierszy CSV.');
   },visible,sessionExpired,'Importuj');
   const sample=button('Pobierz wzór CSV',()=>download('wzor-importu-kosztow.csv',csv([importHeaders])));
   importer.insertBefore(sample,importer.lastChild);
   importer.insertBefore(node('p','Od 1 do 200 wierszy. Użyj stałej, unikalnej referencji i UUID zamówienia dla pozycji powiązanych.','fin-note'),importer.lastChild);
   parent.append(importer,node('p','Zakupy magazynowe są widoczne w rejestrze. W wyniku są ujmowane jako koszty towaru przypisane do zamówień.','fin-note'));
   table(parent,columns.entries,data.rows,(cell,row)=>{
    if (!row.voided_at) cell.append(voidForm(row,reload,visible));
   });
  }

  function voidForm(entry,reload,visible) {
   return form('Wycofaj wpis',[field('description','Uzasadnienie',{required:true,maxLength:300})],async v=>{
    await write('void',entry.store_id,{id:entry.id,description:v.description});
    if (visible()) await reload('Wycofano wpis. Zmiana jest widoczna w historii.');
   },visible,sessionExpired,'Wycofaj');
  }

  function renderSettings(parent,data,visible) {
   const storePicker=field('store','Ustawienia sklepu',{choices:[['','Wybierz sklep'],...choiceStores()],value:scope.p_store || ''});
   storePicker.control.onchange=()=>{
    selector.value=storePicker.control.value;
    updateScope();
    refresh();
   };
   parent.append(storePicker.wrapper);
   if (!data) return;
   const store=scope.p_store, settings=data.settings;
   const reload=message=>refresh(message);
   const config=form('Polityka finansowa i alokacja',[
    field('currency','Waluta ewidencji',{choices:[['PLN','PLN']],value:settings.currency}),
    field('recognition','Rozpoznanie przychodu',{choices:policies,value:settings.recognition}),
    field('tax','Domyślny VAT sprzedaży (%)',{inputMode:'decimal',value:formatInput(settings.sales_vat_bp)}),
    field('allocation','Wspólne wydatki kampanii',{choices:[['none','Bez alokacji'],['revenue','Według udziału w przychodzie kampanii']],
     value:settings.marketing_allocation})
   ],async v=>{
    await write('settings',store,{revision:settings.revision,currency:v.currency,recognition:v.recognition,
     sales_vat_bp:minor(v.tax,true),marketing_allocation:v.allocation});
    if (visible()) await reload('Zapisano ustawienia sklepu.');
   },visible,sessionExpired);
   config.open=true;
   parent.append(config,node('p','Polityka i VAT są zapisywane przy nowych zamówieniach. Starsze rozliczenia można uzupełnić w szczegółach zamówienia.','fin-note'));
   const prices=form('Dodaj cenę zakupu SKU',[
    field('sku','SKU / wariant',{required:true,maxLength:80}),
    field('gross','Cena jednostkowa brutto',{required:true,inputMode:'decimal'}),
    field('vat','VAT w cenie jednostkowej',{required:true,inputMode:'decimal'}),
    field('certainty','Pewność',{choices:qualities})
   ],async (v,attempt)=>{
    await write('price',store,{id:attempt.id,sku:v.sku,gross_grosz:minor(v.gross),vat_grosz:minor(v.vat),certainty:v.certainty});
    if (visible()) await reload('Zapisano nową cenę dla przyszłych zamówień.');
   },visible,sessionExpired);
   parent.append(prices,node('h3','Historia kosztów zakupu SKU'));
   table(parent,[integer('SKU / wariant','sku'),amount('Cena brutto','gross_grosz'),amount('VAT','vat_grosz'),
    amount('Cena netto',row=>row.gross_grosz-row.vat_grosz),
    integer('Pewność',row=>row.certainty==='actual'?'Rzeczywisty':'Szacowany'),
    integer('Zapisano',row=>dateTime(row.changed_at)),integer('Administrator','actor_id')],data.prices);
   renderAudit(parent,data.audit);
  }

  function renderAudit(parent,audit) {
   if (!audit.length) return;
   const history=node('details');
   history.append(node('summary','Historia zmian ustawień i danych'));
   const actions={settings:'Ustawienia sklepu',review:'Sprawdzenie zamówienia',item:'Koszt jednostkowy'};
   for (const row of audit) {
    const group=node('details');
    group.append(node('summary',dateTime(row.changed_at)+' · '+actions[row.action]+' · '+row.actor_id));
    if (row.previous && Object.keys(row.previous).length) group.append(node('p','Przed zmianą'));
    if (row.previous && Object.keys(row.previous).length) group.append(node('div',formatAudit(row.action,row.previous),'store-setting'));
    group.append(node('p','Po zmianie'),node('div',formatAudit(row.action,row.current_data),'store-setting'));
    history.append(group);
   }
   parent.append(history);
  }

  function formatAudit(action,data) {
   const names={recognition:'Rozpoznanie przychodu',currency:'Waluta',sales_vat_bp:'VAT sprzedaży (%)',
    sales_vat_exact:'Kwota VAT sprzedaży',campaign:'Kampania',reviewed_at:'Potwierdzenie rozliczenia',
    marketing_allocation:'Alokacja reklamy',unit_gross_grosz:'Cena zakupu brutto',unit_vat_grosz:'VAT ceny zakupu',
    certainty:'Pewność',reason:'Powód'};
   const wanted=action==='settings' ? ['currency','recognition','sales_vat_bp','marketing_allocation'] :
    action==='item' ? ['unit_gross_grosz','unit_vat_grosz','certainty','reason'] :
    ['recognition','sales_vat_bp','sales_vat_exact','campaign','reviewed_at'];
   const formats={recognition:value=>policies.find(([key])=>key===value)?.[1],sales_vat_bp:value=>value==null?null:decimal(value/100),
    sales_vat_exact:money,unit_gross_grosz:money,unit_vat_grosz:money,reviewed_at:dateTime,
    certainty:value=>qualities.find(([key])=>key===value)?.[1],
    marketing_allocation:value=>value==='revenue'?'Według przychodu kampanii':'Bez alokacji'};
   return wanted.filter(key=>Object.hasOwn(data,key)).map(key=>names[key]+' · '+
    ((formats[key] ? formats[key](data[key]) : data[key]) ?? '—')).join('\n');
  }

  function orderDetails(data,box,visible,reload) {
   const {order,review,items,entries,audit}=data;
   const kpis=node('div',null,'fin-kpis');
   kpis.append(card('Wartość brutto',money(order.ordered),'VAT '+money(order.order_vat)),
    card('Wpływy potwierdzone',money(order.receipts),'Odnotowane zwroty '+money(order.refunds)),
    card('Przychód rozpoznany netto',money(order.revenue_net),'Brutto '+money(order.revenue_gross)+' · VAT '+money(order.revenue_vat)),
    card('Znane koszty netto',money(order.known_actual_net),'Szacunki netto '+money(order.known_estimated_net)),
    card('Marża produktowa',money(order.product_margin),null,order.product_margin),
    card('Wynik po kosztach zmiennych',money(order.contribution),'Bez wspólnych kosztów sklepu',order.contribution));
   box.append(kpis);
   if (order.known_cost_gross != null) box.append(node('p','Znane koszty brutto '+money(order.known_cost_gross)+
    ' · wykazany VAT '+money(order.known_cost_vat),'fin-note'));
   box.append(node('p','Dostawa dla klienta '+money(order.shipping_grosz)+' · opłata dla klienta '+money(order.fee_grosz)+
    ' · rabat '+money(order.discount_grosz),'fin-note'));
   if (order.gaps.length) box.append(node('p',gapText(order.gaps),'fin-alert'));

   const check=form('Sprawdź rozliczenie i VAT',[
    field('recognition','Rozpoznanie przychodu',{choices:policies,value:review.recognition}),
    field('rate','VAT sprzedaży (%)',{value:formatInput(review.sales_vat_bp),inputMode:'decimal'}),
    field('exact','Dokładna kwota VAT zamówienia',{value:formatInput(review.sales_vat_exact),inputMode:'decimal'}),
    field('campaign','Kampania przypisana do zamówienia',{maxLength:100,value:review.campaign || ''}),
    field('reviewed','Sprawdzono kompletność kosztów i kwot',{value:Boolean(review.reviewed_at && !order.gaps.includes('review_missing')),wide:true,check:true})
   ],async v=>{
    await write('review',order.store_id,{order_id:order.id,revision:review.revision,recognition:v.recognition,
     sales_vat_bp:minor(v.rate,true),vat_grosz:minor(v.exact,true),campaign:v.campaign || null,reviewed:v.reviewed==='on'});
    if (visible()) await reload('Zapisano rozliczenie.');
   },visible,sessionExpired);
   check.insertBefore(node('p','Podana kwota VAT ma pierwszeństwo przed stawką. Potwierdź kompletność także wtedy, gdy dana kategoria kosztów nie wystąpiła.','fin-note'),check.lastChild);
   box.append(check,costForm(order.store_id,order.id,reload,visible),node('h4','Koszt towaru według pozycji zamówienia'));
   if (order.refunds || order.fulfillment_status==='cancelled') box.append(node('p',
    'Jeśli towar wrócił do magazynu, skoryguj zużyty koszt towaru i zapisz uzasadnienie.','fin-note'));

   for (const item of items) {
    const cost=item.cost;
    const editor=form(item.sku+' · '+item.name+' · '+item.quantity+' szt. · '+
     (cost ? money(cost.unit_gross_grosz)+' / szt. · '+(cost.certainty==='actual'?'rzeczywisty':'szacowany') : 'koszt nieuzupełniony'),[
     field('gross','Koszt brutto / szt.',{required:true,inputMode:'decimal',value:formatInput(cost?.unit_gross_grosz)}),
     field('vat','VAT / szt.',{required:true,inputMode:'decimal',value:formatInput(cost?.unit_vat_grosz)}),
     field('certainty','Pewność',{choices:qualities,value:cost?.certainty || 'actual'}),
     field('description','Powód korekty lub źródło kosztu',{required:true,maxLength:300,wide:true}),
    ],async v=>{
     await write('item',order.store_id,{item_id:item.id,gross_grosz:minor(v.gross),vat_grosz:minor(v.vat),
      certainty:v.certainty,changed_at:cost?.changed_at || null,description:v.description});
     if (visible()) await reload('Zapisano koszt zamówienia.');
    },visible,sessionExpired);
    editor.classList.add('fin-item');
    box.append(editor);
   }
   box.append(node('h4','Pozycje rejestru dla zamówienia'));
   const cols=columns.entries.filter(column=>!['Sklep','Zamówienie','Netto'].includes(column.label));
   table(box,cols,entries,(cell,entry)=>{
    if (!entry.voided_at) cell.append(voidForm(entry,reload,visible));
   });
   renderAudit(box,audit);
   box.append(button('Eksportuj rozliczenie CSV',()=>{
    const entryCols=columns.entries;
    const rows=entries.map(e=>({...e,order_number:order.order_number,net_grosz:e.vat_grosz==null?null:e.amount_grosz-e.vat_grosz}));
    download('drop-'+order.order_number+'.csv',csv([
     ...downloadSpec('orders',[order]),[],['SKU / wariant','Produkt','Ilość','Koszt brutto / szt.','VAT / szt.','Pewność'],
     ...items.map(i=>[i.sku,i.name,i.quantity,i.cost?.unit_gross_grosz==null?null:i.cost.unit_gross_grosz/100,
      i.cost?.unit_vat_grosz==null?null:i.cost.unit_vat_grosz/100,i.cost?.certainty]),
     [],...downloadSpec('entries',rows)
    ]));
   }));
  }

  function mountOrder(order,visible) {
   const root=$('orderFinance'), wasOpen=root.dataset.order===order.id && Boolean(root.querySelector('details')?.open);
   root.dataset.order=order.id;
   const panel=node('details'), body=node('div');
   const feedback=node('p','');
   feedback.setAttribute('role','status');
   panel.append(node('summary','Rozliczenie zamówienia'),feedback,body);
   root.replaceChildren(panel);
   const current=()=>visible() && panel.isConnected;
   let started=false,version=0;
   async function load(message='') {
    const ticket=++version;
    feedback.textContent='Pobieranie rozliczenia…';
    body.inert=true;
    try {
     const data=await rpc('order',{p_order:order.id});
     if (!current() || ticket!==version) return;
     if (!data) throw new Error('Order missing');
     body.replaceChildren();
     orderDetails(data,body,current,load);
     feedback.textContent=message;
     started=true;
     if (message && active) refresh();
    } catch (error) {
     if (current() && ticket===version && !sessionExpired(error)) {
      feedback.textContent='Nie udało się pobrać rozliczenia.';
      body.replaceChildren(button('Odśwież rozliczenie',()=>load()));
     }
    } finally { if (ticket===version) body.inert=false; }
   }
   panel.ontoggle=()=>{
    if (panel.open && !started && !body.inert) load();
   };
   panel.open=wasOpen;
   return panel;
  }

  async function refresh(message='') {
   if (!active) return;
   const ticket=++stamp, visible=()=>active && stamp===ticket;
   content.inert=true;
   content.setAttribute('aria-busy','true');
   status.textContent='Pobieranie danych finansowych…';
   try {
    const kind=view;
    if (kind!=='settings' && (!scope.p_from || !scope.p_to || scope.p_from>scope.p_to ||
     Date.parse(scope.p_to)-Date.parse(scope.p_from)>365*86400000)) {
     const invalid=new Error();
     invalid.status=422;
     throw invalid;
    }
    const data=kind==='settings' ? (scope.p_store ? await rpc('config',{p_store:scope.p_store}) : null) :
     await read(kind,page);
    if (!visible()) return;
    if (kind!=='overview' && kind!=='settings' && page>0 && page*pageSize>=data.total) {
     page=Math.max(0,Math.ceil(data.total/pageSize)-1);
     return refresh(message);
    }
    content.replaceChildren();
    if (kind==='overview') overview(content,data);
    else if (kind==='settings') renderSettings(content,data,visible);
    else {
     const names={orders:'Rentowność zamówień',products:'Rentowność produktów',stores:'Rentowność sklepów',
      marketing:'Marketing i kampanie',entries:'Rejestr kosztów'};
     const toolbar=node('div',null,'fin-toolbar');
     const exportButton=button('Eksportuj CSV',async event=>{
      const trigger=event.currentTarget;
      const run=exportRows(kind,page ? {rows:[],total:data.total} : data,visible);
      if (!page) return run({currentTarget:trigger});
      trigger.disabled=true;
      try {
       const first=await read(kind,0);
       if (visible()) await exportRows(kind,first,visible)({currentTarget:trigger});
      } catch (error) {
       if (visible() && !sessionExpired(error)) status.textContent='Nie udało się przygotować eksportu.';
      } finally { trigger.disabled=false; }
     });
     exportButton.disabled=!data.total;
     toolbar.append(node('h2',names[kind]),exportButton);
     content.append(toolbar);
     if (kind==='entries') renderLedger(content,data,visible);
     else {
      if (kind==='marketing') content.append(node('p',
       'Kampanie łączymy po nazwie w obrębie sklepu. Wskaźniki odnoszą się do rozpoznanego przychodu netto. Alokacja wykorzystuje budżet sklepu raz.','fin-note'));
      if (kind==='products') content.append(node('p',
       'Przychód i koszty wspólne zamówienia są dzielone wg udziału wartości pozycji przed rabatem. Koszt towaru pochodzi z zapisanej ceny SKU.','fin-note'));
      table(content,columns[kind],data.rows,kind==='orders' ? (cell,row)=>cell.append(button('Rozliczenie',async ()=>{
       try {
        await openOrder(row.id);
        const details=$('orderFinance').querySelector('details');
        if (visible() && details) {
         details.open=true;
         details.scrollIntoView({block:'start'});
        }
       } catch (error) {
        if (visible() && !sessionExpired(error)) status.textContent='Nie udało się otworzyć zamówienia.';
       }
      })) : null);
     }
     if (data.total>pageSize) {
      const previous=button('Poprzednia',()=>{ page--; refresh(); });
      const next=button('Następna',()=>{ page++; refresh(); });
      previous.disabled=page===0;
      next.disabled=(page+1)*pageSize>=data.total;
      const pagination=node('div',null,'queue-pagination');
      pagination.append(previous,node('span','Strona '+(page+1)+' z '+Math.ceil(data.total/pageSize)),next);
      content.append(pagination);
     }
    }
    status.textContent=message;
   } catch (error) {
    if (visible() && !sessionExpired(error)) {
     content.replaceChildren();
     status.textContent=error.status===422 ? 'Ustaw poprawny okres do 366 dni.' : 'Nie udało się pobrać danych finansowych.';
    }
   } finally {
    if (visible()) {
     content.inert=false;
     content.setAttribute('aria-busy','false');
    }
   }
  }

  for (const tab of tabs) tab.onclick=()=>showTab(tab.dataset.finance);
  selector.onchange=()=>{
   updateScope();
   page=0;
   refresh();
  };
  $('financeFilters').onsubmit=event=>{
   event.preventDefault();
   updateScope();
   page=0;
   refresh();
  };
  return {
   open,close,mountOrder,
   setStores(items) {
    stores=items;
    selector.replaceChildren(choice('','Wszystkie'),...choiceStores().map(([key,title])=>choice(key,title)));
    const day=today(), date=new Date(day+'T12:00Z');
    date.setUTCDate(date.getUTCDate()-29);
    $('financeFrom').value=date.toISOString().slice(0,10);
    $('financeTo').value=day;
   },
   clear() {
    close();
    stores=[];
    scope=null;
    view='overview';
    page=0;
    for (const tab of tabs) tab.setAttribute('aria-pressed',String(tab.dataset.finance===view));
    selector.replaceChildren();
    $('financeSku').value='';
    $('financeStatus').value='';
    $('orderFinance').replaceChildren();
   }
  };
 }
 root.createDropFinance=createFinance;
})(globalThis);
