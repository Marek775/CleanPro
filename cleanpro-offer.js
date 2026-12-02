(function () {
 'use strict';
 const offer = document.getElementById('oferta');
 const config = window.DropConfig;
 const layout = offer.querySelector('.cp-offer-layout');
 const grid = offer.querySelector('.cp-bundle-grid');
 const options = [...layout.querySelectorAll('[data-offer-bundle]')];
 const views = [...layout.querySelectorAll('[data-offer-view]')];
 const photo = document.getElementById('cp-offer-photo');
 const add = document.getElementById('cp-offer-add');
 const feedback = document.getElementById('cp-offer-feedback');
 const barPhoto = document.querySelector('.cp-bottom img');
 const formatter = new Intl.NumberFormat(config.store.locale,{
  style:'currency',currency:config.store.currency,maximumFractionDigits:0
 });
 const money = amount => formatter.format(amount);
 const gallery = {
  Basic:['assets/replaceable_brush.webp','Wizualizacja mocowania wymiennej szczotki CleanPro'],
  Plus:['assets/brush_closeup.webp','Wizualizacja głowicy i włosia szczotki CleanPro'],
  Premium:['assets/package_set.webp','Poglądowe zdjęcie urządzenia CleanPro, końcówek i opakowania']
 };
 const inUse = ['assets/cleaning_demo.webp','Wizualizacja głowicy CleanPro przy czyszczeniu kostki'];
 const bundles = options.map(option => {
  const name = option.dataset.offerBundle;
  const source = grid.querySelector('[data-bundle="'+name+'"]');
  const contents = Array.from(source.closest('.cp-bundle').querySelectorAll('li'),part => part.textContent.trim());
  const price = config.bundles[name];
  option.querySelector('small').textContent = money(price);
  return {name,source,contents,price};
 });
 const contents = new Set(bundles.flatMap(bundle => bundle.contents));
 const compare = document.getElementById('cp-offer-compare-rows');
 let current;
 let view = 'bundle';

 function comparisonRow(label,values) {
  const row = document.createElement('tr');
  const heading = document.createElement('th');
  heading.scope = 'row';
  heading.textContent = label;
  row.append(heading);
  values.forEach((value,index) => {
   const cell = document.createElement('td');
   cell.dataset.bundleColumn = bundles[index].name;
   cell.textContent = value;
   row.append(cell);
  });
  compare.append(row);
 }

 for (const part of contents) {
  comparisonRow(part,bundles.map(bundle => bundle.contents.includes(part) ? 'Tak' : '—'));
 }
 comparisonRow('Cena demo',bundles.map(bundle => money(bundle.price)));
 const columns = [...compare.querySelectorAll('[data-bundle-column]')];
 [...compare.closest('table').tHead.rows[0].cells].slice(1).forEach((cell,index)=>{
  cell.dataset.bundleColumn = bundles[index].name;
  columns.push(cell);
 });

 function showView(name) {
  view = name;
  const [src,alt] = view==='use' ? inUse : gallery[current.name];
  photo.src = src;
  photo.alt = alt;
  views.forEach(button => button.setAttribute('aria-pressed',String(button.dataset.offerView===view)));
 }

 function choose(name) {
  const index = bundles.findIndex(bundle => bundle.name===name);
  if (index<0) return;
  current = bundles[index];
  const previous = bundles[index-1];
  const extras = previous ? current.contents.filter(part=>!previous.contents.includes(part)) : [];
  options.forEach(button=>button.setAttribute('aria-pressed',String(button.dataset.offerBundle===name)));
  columns.forEach(cell => {cell.dataset.current=String(cell.dataset.bundleColumn===name);});
  document.getElementById('cp-offer-name').textContent = name;
  document.getElementById('cp-offer-badge').hidden = name!==config.recommended;
  document.getElementById('cp-offer-price').textContent = money(current.price);
  document.getElementById('cp-offer-difference').textContent = previous && extras.length
   ? '+'+money(current.price-previous.price)+' względem '+previous.name+' · '+extras.join(', ')
   : 'Urządzenie z uniwersalną szczotką na start.';
  document.getElementById('cp-offer-includes').replaceChildren(...current.contents.map(part=>{
   const line = document.createElement('li');
   line.textContent = part;
   line.classList.toggle('cp-offer-added-part',extras.includes(part));
   return line;
  }));
  add.textContent = 'Dodaj '+name+' do koszyka';
  feedback.textContent = '';
  document.getElementById('cp-bar-name').textContent = 'CleanPro '+name+' · demo';
  document.getElementById('cp-bar-price').textContent = money(current.price);
  barPhoto.src = gallery[name][0];
  showView(view);
 }

 options.forEach(button => button.addEventListener('click',()=>choose(button.dataset.offerBundle)));
 views.forEach(button => button.addEventListener('click',()=>showView(button.dataset.offerView)));
 add.addEventListener('click',()=>current.source.click());
 document.addEventListener('cleanpro:bundle-added',event=>{
  const {name,added,quantity} = event.detail;
  if (name!==current.name) return;
  feedback.textContent = added ? 'Dodano CleanPro '+name+' · '+quantity+' szt. w koszyku.'
   : 'W koszyku jest już maksymalna liczba sztuk tego zestawu.';
 });
 choose(config.recommended);
 offer.classList.add('cp-offer-ready');
 grid.hidden = true;
 layout.hidden = false;
})();
