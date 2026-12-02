(function () {
 'use strict';
 const $ = id => document.getElementById(id);
 const icons = {
  bag:'<path d="M5 8h14l2 13H3L5 8Z"/><path d="M8 9V6a4 4 0 0 1 8 0v3m2-6 2-1"/>',
  home:'<path d="m3 10 9-7 9 7v10H3Z"/><path d="M9 20v-6h6v6"/>',
  cart:'<path d="M2 3h3l3 12h10l3-9H6"/><circle cx="9" cy="20" r="1"/><circle cx="18" cy="20" r="1"/>',
  chart:'<path d="M3 20h18M5 17v-6h3v6m3 0V4h3v13m3 0V8h3v9"/>',
  megaphone:'<path d="m3 10 13-5v14L3 15v-5Zm4 7 2 4m10-13 2-2m-2 7h3m-3 4 2 2"/>',
  layers:'<path d="m12 3 9 5-9 5-9-5 9-5Zm-9 9 9 5 9-5m-18 4 9 5 9-5"/>',
  truck:'<path d="M3 5h12v12H3Zm12 5h4l3 4v3h-7"/><circle cx="7" cy="18" r="2"/><circle cx="18" cy="18" r="2"/>',
  users:'<circle cx="9" cy="7" r="3"/><path d="M3 20v-3a4 4 0 0 1 4-4h4a4 4 0 0 1 4 4v3m2-16a3 3 0 0 1 0 6m1 3a4 4 0 0 1 3 4v3"/>',
  box:'<path d="m12 3 9 5v8l-9 5-9-5V8l9-5Zm0 10 9-5m-9 5L3 8m9 5v8M7.5 5.5l9 5"/>',
  return:'<path d="M9 8H5l4-4M5 8l4 4m-4-4h9a5 5 0 0 1 0 10h-3"/>',
  mail:'<rect x="3" y="5" width="18" height="14" rx="2"/><path d="m4 7 8 6 8-6"/>',
  settings:'<path d="M10 3h4l1 3 3-1 2 3-2 3 2 2-2 4-3-1-1 3h-4l-1-3-3 1-2-4 2-2-2-3 2-3 3 1Z"/><circle cx="12" cy="11" r="2.5"/>',
  store:'<path d="M4 10v10h16V10m-11 10v-6h6v6M3 6l2-3h14l2 3 1 4c0 3-4 3-5 0-1 3-4 3-5 0-1 3-4 3-5 0-1 3-5 3-5 0Z"/>',
  menu:'<path d="M4 6h16M4 12h16M4 18h16"/>',
  search:'<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4 4"/>',
  bell:'<path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9m-8 12a2 2 0 0 0 4 0"/>',
  chevron:'<path d="m6 9 6 6 6-6"/>',
  calendar:'<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M7 3v4m10-4v4M3 10h18"/>',
  arrow:'<path d="M4 12h15m-5-5 5 5-5 5"/>',
  alert:'<path d="M10.3 4a2 2 0 0 1 3.4 0l8 14a1.8 1.8 0 0 1-1.6 2.7H3.9a1.8 1.8 0 0 1-1.6-2.7l8-14ZM12 9v4m0 4h.01"/>',
  refresh:'<path d="M20 6v5h-5m5 0a8 8 0 1 0-1 6"/>',
  x:'<path d="m6 6 12 12M18 6 6 18"/>',
  coins:'<ellipse cx="9" cy="8" rx="5.5" ry="3"/><path d="M3.5 8v7c0 4 11 4 11 0V8M3.5 12c0 4 11 4 11 0m3.5-1c2-.3 3-1 3-2V6c0-2-4-3-7-2m0 1c2 2 7 2 7 1m-4 9c2-.1 4-1 4-2v-3"/>',
  trend:'<path d="m3 17 6-6 4 4 7-9m-5 0h5v5"/>'
 };
 function node(tag,text,className) {
  const element=document.createElement(tag);
  if (text != null) element.textContent=text;
  if (className) element.className=className;
  return element;
 }
 function hydrate(icon) {
  // All icon paths are static local markup. No API value enters an SVG.
  if (!Object.hasOwn(icons,icon.dataset.icon) || icon.firstChild) return;
  icon.setAttribute('aria-hidden','true');
  icon.innerHTML='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">'+icons[icon.dataset.icon]+'</svg>';
 }
 function icon(name,style) {
  const element=node('span',null,style);
  element.dataset.icon=name;
  hydrate(element);
  return element;
 }

 const mobile=matchMedia('(max-width:768px)');
 function closeOverlay(focus=false) {
  const origin=$('hamburger').getAttribute('aria-expanded')==='true' ? $('hamburger') : null;
  $('adminSidebar').classList.remove('is-open');
  $('sidebarOverlay').hidden=true;
  $('hamburger').setAttribute('aria-expanded','false');
  $('moreNav').setAttribute('aria-expanded','false');
  for (const target of [$('workspace'),document.querySelector('.topbar'),document.querySelector('.mobile-nav')]) target.inert=false;
  document.body.classList.remove('menu-open');
  if (focus) (menuTrigger || origin)?.focus();
 }
 let menuTrigger;
 function toggleOverlay(event) {
  if (!$('sidebarOverlay').hidden) {
   closeOverlay(true);
   return;
  }
  menuTrigger=event.currentTarget;
  $('adminSidebar').classList.add('is-open');
  $('sidebarOverlay').hidden=false;
  $('hamburger').setAttribute('aria-expanded','true');
  $('moreNav').setAttribute('aria-expanded','true');
  for (const target of [$('workspace'),document.querySelector('.topbar'),document.querySelector('.mobile-nav')]) target.inert=true;
  document.body.classList.add('menu-open');
  ($('adminNavigation').querySelector('[aria-current]') || $('adminNavigation').querySelector('button')).focus();
 }
 function collapseSearch() {
  $('globalSearch').classList.remove('is-open');
  $('mobileSearch').setAttribute('aria-expanded','false');
 }

 function labelTable(table) {
  if (!table || !table.closest('.scroll')) return;
  const labels=[...(table.tHead?.rows[0]?.cells || [])].map(cell=>cell.textContent.trim());
  for (const body of table.tBodies) for (const row of body.rows) for (const cell of row.cells)
   if (labels[cell.cellIndex]) cell.dataset.label=labels[cell.cellIndex];
 }

 window.DropAdminShell={
  mount({navigate,search}) {
   document.querySelectorAll('[data-icon]').forEach(hydrate);
   document.addEventListener('click',event=>{
    const button=event.target.closest('button[data-route]');
    if (button && !$('adminShell').hidden) navigate(button.dataset.route);
   });
   $('hamburger').onclick=$('moreNav').onclick=toggleOverlay;
   $('sidebarOverlay').onclick=()=>closeOverlay(true);
   $('profileNav').onclick=()=>$('profileDialog').showModal();
   $('closeProfile').onclick=()=>$('profileDialog').close();
   $('notificationNav').onclick=()=>{
    navigate('dashboard');
    const target=$('dashboardAlertsCard');
    target.focus({preventScroll:true});
    target.scrollIntoView({block:'start'});
   };
   $('mobileSearch').onclick=()=>{
    const open=$('globalSearch').classList.toggle('is-open');
    $('mobileSearch').setAttribute('aria-expanded',String(open));
    if (open) $('globalSearchInput').focus();
   };
   $('globalSearch').onsubmit=event=>{
    event.preventDefault();
    const text=$('globalSearchInput').value.trim();
    if (text) search(text);
   };
   document.addEventListener('keydown',event=>{
    if (event.key==='Escape') {
     if (!$('sidebarOverlay').hidden) closeOverlay(true);
     if ($('globalSearch').classList.contains('is-open')) {
      collapseSearch();
      $('mobileSearch').focus();
     }
    }
   });
   mobile.addEventListener('change',()=>{closeOverlay();collapseSearch();});
   new MutationObserver(records=>{
    const tables=new Set();
    for (const change of records) {
     const table=change.target.closest?.('table');
     if (table) tables.add(table);
     for (const item of change.addedNodes) {
      if (item.nodeType!==1) continue;
      if (item.matches('table')) tables.add(item);
      item.querySelectorAll('table').forEach(added=>tables.add(added));
     }
    }
    tables.forEach(labelTable);
   }).observe($('workspace'),{childList:true,subtree:true});
   document.querySelectorAll('table').forEach(labelTable);
  },
  signIn(email) {
   const name=email || 'Administrator';
   $('adminProfileName').textContent=name;
   $('profileEmail').textContent=name;
   $('adminAvatar').textContent=name.split('@')[0].split(/[._-]+/).filter(Boolean).map(part=>part[0]).slice(0,2).join('').toUpperCase() || 'A';
   $('adminShell').hidden=false;
   document.body.classList.add('signed-in');
  },
  signOut() {
   document.body.classList.remove('signed-in');
   $('adminShell').hidden=true;
   if ($('profileDialog').open) $('profileDialog').close();
   $('globalSearchInput').value='';
   $('adminProfileName').textContent=$('profileEmail').textContent='';
   $('adminAvatar').textContent='A';
   closeOverlay();
   collapseSearch();
  },
  route(route) {
   document.querySelectorAll('#adminNavigation button[data-route],.mobile-nav button[data-route]').forEach(button=>{
    const key=button.dataset.route;
    const bottom=button.closest('.mobile-nav');
    const current=key===route || (bottom && ((key==='operations' && ['operations','logistics','cases','suppliers','inventory'].includes(route))
     || (key==='finance' && route==='marketing')));
    if (current) button.setAttribute('aria-current','page');
    else button.removeAttribute('aria-current');
   });
   closeOverlay();
   collapseSearch();
  },
  badge(state,label) {
   const out=node('span',label || '—','badge');
   out.dataset.state=state;
   return out;
  }
 };

 const zone='Europe/Warsaw';
 const iso=new Intl.DateTimeFormat('sv-SE',{timeZone:zone});
 const dates=new Intl.DateTimeFormat('pl-PL',{day:'numeric',month:'short',year:'numeric',timeZone:'UTC'});
 const amounts=new Intl.NumberFormat('pl-PL',{style:'currency',currency:'PLN',useGrouping:'always'});
 const compact=new Intl.NumberFormat('pl-PL',{notation:'compact',maximumFractionDigits:1});
 const money=value=>value==null?'—':amounts.format(value/100);
 const dayDate=value=>new Date(value+'T12:00Z');
 function move(value,days) {
  const date=dayDate(value);
  date.setUTCDate(date.getUTCDate()+days);
  return date.toISOString().slice(0,10);
 }

 const marks=[
  {name:'Przychód netto',color:'#173f60',key:'net'},
  {name:'Koszty bezpośrednie',color:'#90a6c1',key:'costs'},
  {name:'Wynik zmienny',color:'#22874a',key:'contribution'}
 ];
 const costClasses=[
  {title:'Zakup towaru',color:'#173f60',kinds:['product']},
  {title:'Logistyka',color:'#4e87c9',kinds:['delivery','packaging']},
  {title:'Marketing',color:'#24a15e',kinds:['advertising']},
  {title:'Pozostałe',color:'#9bacc0',kinds:['payment_fee','complaint','subscription','other']}
 ];
 function swatch(color) {
  const out=node('i',null,'swatch');
  out.style.setProperty('--swatch',color);
  out.setAttribute('aria-hidden','true');
  return out;
 }
 function weekLabel(value) {
  const date=dayDate(value), weekday=date.getUTCDay() || 7;
  date.setUTCDate(date.getUTCDate()+4-weekday);
  const first=new Date(Date.UTC(date.getUTCFullYear(),0,1));
  return 'Tydz. '+Math.ceil(((date-first)/86400000+1)/7);
 }

 function drawTrend(container,trend) {
  const shown=trend.slice(-6).map(row=>({...row,costs:row.net!=null && row.contribution!=null ? row.net-row.contribution : null}));
  const known=shown.flatMap(row=>marks.map(metric=>row[metric.key]).filter(value=>value!=null));
  const legend=node('div',null,'chart-legend');
  for (const metric of marks) {
   const label=node('span');
   label.append(swatch(metric.color),document.createTextNode(metric.name));
   legend.append(label);
  }
  container.replaceChildren(legend);
  if (!known.length || known.every(value=>value===0)) {
   container.append(node('div',known.length?'Brak wartości do pokazania w tym okresie.':'Brak danych o sprzedaży i wyniku w tym okresie.','chart-empty'));
  } else {
   const chart=node('div',null,'chart-area'), axis=node('div',null,'chart-axis'), columns=node('div',null,'chart-columns');
   const max=Math.max(0,...known), min=Math.min(0,...known), range=max-min;
   columns.style.setProperty('--zero',String(-min/range));
   columns.append(node('div',null,'chart-gridlines'),node('div',null,'chart-baseline'));
   axis.setAttribute('aria-hidden','true');
   for (let i=0;i<5;i++) axis.append(node('span',compact.format((max-i*range/4)/100)+' zł'));
   for (const row of shown) {
    const column=node('div',null,'chart-week'), bars=node('div',null,'chart-bars');
    column.setAttribute('role','img');
    column.setAttribute('aria-label',weekLabel(row.week)+' · '+marks.map(metric=>metric.name+': '+money(row[metric.key])).join(', '));
    marks.forEach((metric,index)=>{
     const value=row[metric.key];
     if (value==null || value===0) return;
     const bar=node('span',null,'chart-bar');
     bar.title=metric.name+': '+money(value);
     bar.style.setProperty('--swatch',metric.color);
     bar.style.setProperty('--bar',Math.abs(value)/range*100+'%');
     bar.style.setProperty('--baseline',(Math.min(0,value)-min)/range*100+'%');
     bar.style.left=(12+index*25)+'%';
     bars.append(bar);
    });
    column.append(bars,node('small',weekLabel(row.week)));
    columns.append(column);
   }
   chart.append(axis,columns);
   container.append(chart);
  }
  if (shown.some(row=>row.contribution==null)) container.append(node('p','Wynik w niepełnych rozliczeniach jest niedostępny.','chart-note'));
 }

 function drawCosts(container,data) {
  const categories=costClasses.map(group=>{
   const rows=data.filter(row=>group.kinds.includes(row.kind));
   return {...group,amount:rows.reduce((sum,row)=>sum+(row.actual ?? 0),0),known:rows.some(row=>row.actual>0),incomplete:rows.some(row=>row.unknown>0 || row.estimate>0)};
  });
  const total=categories.reduce((sum,group)=>sum+group.amount,0);
  const layout=node('div',null,'cost-grid'), ring=node('div',null,'cost-ring'), center=node('div'), list=node('ul',null,'cost-list');
  let offset=0;
  const segments=[];
  for (const group of categories) {
   if (total && group.known) {
    const next=offset+group.amount/total*100;
    segments.push(group.color+' '+offset+'% '+next+'%');
    offset=next;
   }
   const line=node('li'), label=node('span',null,'cost-label');
   label.append(swatch(group.color),document.createTextNode(group.title));
   line.append(label,node('strong',group.known?money(group.amount)+' ('+Math.round(group.amount/total*100)+'%)':'—'));
   list.append(line);
  }
  if (segments.length) ring.style.setProperty('--segments','conic-gradient('+segments.join(',')+')');
  center.append(node('strong',total ? money(total) : '—'),node('small','koszty znane'));
  ring.append(center);
  layout.append(ring,list);
  container.replaceChildren(layout);
  if (!total || categories.some(group=>group.incomplete))
   container.append(node('p',total?'Wykres obejmuje tylko zapisane koszty rzeczywiste netto.':'Brak danych o rzeczywistych kosztach do pokazania.','chart-note'));
 }

 function kpi(label,value,which,note,direction=0) {
  const card=node('div',null,'dash-kpi'), dl=node('dl');
  dl.append(node('dt',label),node('dd',value));
  card.append(icon(which,'dash-kpi-icon'),dl,node('p',note,'dash-kpi-note'+(direction>0?' trend-up':direction<0?' trend-down':'')));
  return card;
 }
 function delta(current,previous) {
  if (current==null || !(previous>0)) return ['Brak podstawy porównania',0];
  const change=(current-previous)/previous*100;
  const value=new Intl.NumberFormat('pl-PL',{maximumFractionDigits:1,signDisplay:'exceptZero'}).format(change);
  return [(change>0?'↑ ':change<0?'↓ ':'')+value+'% względem poprzedniego okresu',Math.sign(change)];
 }
 function alert(title,detail,which,severity,route) {
  const out=node(route?'button':'div',null,'dash-alert '+severity), words=node('span');
  if (route) {
   out.type='button';
   out.dataset.route=route;
  }
  words.append(node('strong',title),node('small',detail));
  out.append(icon(which),words);
  if (route) out.append(icon('arrow'));
  return out;
 }

 window.createDropDashboard=({request,storeName,labels,openOrder,sessionExpired})=>{
  const kpis=$('dashboardKpis'), trend=$('dashboardTrend'), costs=$('dashboardCosts'), recent=$('dashboardRecent'), alerts=$('dashboardAlerts');
  const presets=[...$('periodPresets').querySelectorAll('button')];
  let stamp=0, active=false, store='', totals=null, queueData=null, start, end, selected='30';

  function setDates(preset) {
   selected=preset;
   end=iso.format(new Date());
   start=preset==='month' ? end.slice(0,8)+'01' : move(end,1-Number(preset));
  }
  function showDates() {
   $('dashboardFrom').defaultValue=$('dashboardFrom').value=start;
   $('dashboardTo').defaultValue=$('dashboardTo').value=end;
   $('periodLabel').textContent=start===end ? dates.format(dayDate(end)) : dates.formatRange(dayDate(start),dayDate(end));
   for (const button of presets) button.setAttribute('aria-pressed',String(button.dataset.days===selected));
  }

  function showKpis(current,previous) {
   kpis.replaceChildren(
    kpi('Wartość zamówień',money(current?.ordered),'cart',...delta(current?.ordered,previous?.ordered)),
    kpi('Liczba zamówień',current?.count ?? '—','box',...delta(current?.count,previous?.count)),
    kpi('Wpłaty potwierdzone',money(current?.cash_period),'coins',current?.cash_period===0?'Brak wpływów w rejestrze':'Według daty wpływu'),
    kpi('Marża produktowa',money(current?.product_margin),'trend',current?.product_margin==null?'Po uzupełnieniu rozliczeń':'Z rozliczonych zamówień',Math.sign(current?.product_margin ?? 0)));
   $('sidebarOrders').hidden=current?.count==null;
   $('sidebarOrders').textContent=current?.count ?? '';
  }
  function showRecent(rows,message) {
   recent.replaceChildren();
   if (!rows.length) {
    recent.append(node('p',message || 'Brak zamówień dla wybranego sklepu.','muted'));
    return;
   }
   const table=node('table'), thead=node('thead'), header=node('tr'), body=node('tbody');
   for (const label of ['Nr zamówienia','Sklep','Wartość','Status']) {
    const th=node('th',label);
    th.scope='col';
    header.append(th);
   }
   thead.append(header);
   for (const row of rows) {
    const tr=node('tr'), id=node('td'), status=node('td'), link=node('button',row.order_number || row.id,'order-link');
    link.type='button';
    link.onclick=async()=>{
     try { await openOrder(row.id); }
     catch (error) {
      if (!sessionExpired(error)) {
       $('dashboardFeedback').textContent='Nie udało się otworzyć zamówienia.';
       $('dashboardFeedback').hidden=false;
      }
     }
    };
    id.append(link);
    status.append(window.DropAdminShell.badge(row.fulfillment_status,labels[row.fulfillment_status]));
    tr.append(id,node('td',storeName(row.store_id)),node('td',money(row.total_grosz)),status);
    body.append(tr);
   }
   table.append(thead,body);
   recent.append(table);
  }

  function showAlerts() {
   alerts.replaceChildren();
   const late=queueData?.find(group=>group.kind==='overdue')?.total;
   const cases=queueData?.find(group=>group.kind==='cases')?.total;
   const count=(totals?.incomplete || 0)+(totals?.losses || 0)+(totals?.incomplete_shared || 0)+(late || 0)+(cases || 0);
   $('dashboardAlertCount').textContent=count || '';
   $('dashboardAlertCount').hidden=$('notificationDot').hidden=!count;
   if (totals?.incomplete) alerts.append(alert('Niepełne rozliczenia: '+totals.incomplete,'Uzupełnij koszty, aby wyliczyć rentowność','box','warning','financial-orders'));
   if (totals?.losses) alerts.append(alert('Zamówienia ze stratą: '+totals.losses,'Sprawdź rozliczenia zamówień','trend','warning','financial-orders'));
   if (totals?.incomplete_shared) alerts.append(alert('Niepełne koszty wspólne: '+totals.incomplete_shared,'Sprawdź wydatki i VAT','alert','','financial-entries'));
   if (late) alerts.append(alert('Opóźnione wysyłki: '+late,'Sprawdź kolejkę logistyczną','truck','','logistics'));
   if (cases) alerts.append(alert('Otwarte sprawy: '+cases,'Zwroty i reklamacje do obsłużenia','return','','cases'));
   if (!count) alerts.append(alert(totals || queueData ? 'Brak alertów w dostępnych danych' : 'Brak danych o alertach',
    totals?.count && !totals.incomplete ? 'Dane dla wybranego okresu i sklepu.' : 'Sprawdź wybrany okres i stan rozliczeń.','bell','empty'));
  }

  function readReport(from,to) {
   return request('/rest/v1/rpc/drop_finance_report','POST',{p_from:from,p_to:to,p_store:store||null,p_sku:null,p_status:null,p_page:0,p_kind:'overview'});
  }
  async function load() {
   if (!active) return;
   const ticket=++stamp, valid=()=>active && ticket===stamp;
   showDates();
   $('dashboardFeedback').hidden=false;
   $('dashboardFeedback').textContent='Pobieranie danych…';
   kpis.setAttribute('aria-busy','true');
   const scope=store;
   totals=null;
   showKpis();
   drawTrend(trend,[]);
   drawCosts(costs,[]);
   showRecent([],'Pobieranie zamówień…');
   showAlerts();
   const span=Math.round((dayDate(end)-dayDate(start))/86400000)+1;
   const recentArgs=new URLSearchParams({select:'id,order_number,store_id,total_grosz,fulfillment_status',order:'created_at.desc,id.desc',limit:'5'});
   if (scope) recentArgs.set('store_id','eq.'+scope);
   const report=Promise.allSettled([readReport(start,end),readReport(move(start,-span),move(start,-1))]).then(([current,previous])=>{
    if (!valid()) return;
    if (current.status==='rejected') {
     if (!sessionExpired(current.reason)) $('dashboardFeedback').textContent='Nie udało się pobrać podsumowania dla wybranego okresu.';
    } else {
     const data=current.value;
     totals=data?.totals || null;
     showKpis(totals,previous.status==='fulfilled'?previous.value?.totals:null);
     drawTrend(trend,data?.trend || []);
     drawCosts(costs,data?.costs || []);
     showAlerts();
     $('dashboardFeedback').textContent='';
     $('dashboardFeedback').hidden=true;
    }
    kpis.setAttribute('aria-busy','false');
   });
   const newest=request('/rest/v1/orders?'+recentArgs).then(rows=>{
    if (valid()) showRecent(rows);
   }).catch(error=>{
    if (valid() && !sessionExpired(error)) showRecent([],'Nie udało się odczytać ostatnich zamówień.');
   });
   await Promise.all([report,newest]);
  }

  for (const button of presets) button.onclick=()=>{setDates(button.dataset.days);load();};
  $('periodForm').onsubmit=event=>{
   event.preventDefault();
   const from=$('dashboardFrom').value,to=$('dashboardTo').value;
   if (!from || !to || from>to || dayDate(to)-dayDate(from)>365*86400000) {
    $('dashboardFeedback').textContent='Wybierz prawidłowy okres do 366 dni.';
    $('dashboardFeedback').hidden=false;
    return;
   }
   start=from;end=to;selected='';
   $('periodCustom').open=false;
   load();
  };
  setDates('30');
  return {
   open(){active=true;load();},
   refresh:load,
   close(){active=false;stamp++;},
   setStore(next){store=next;queueData=null;showAlerts();if(active)load();},
   setQueue(data,scope){if(store===scope){queueData=data;showAlerts();}},
   clear() {
    active=false;stamp++;store='';totals=null;queueData=null;setDates('30');
    $('periodCustom').open=false;
    for (const area of [kpis,trend,costs,recent,alerts]) area.replaceChildren();
    $('sidebarOrders').hidden=$('notificationDot').hidden=$('dashboardAlertCount').hidden=true;
   }
  };
 };
})();
