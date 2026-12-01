(function (root, build) {
  const renderer = build();
  if (typeof module === 'object' && module.exports) module.exports = renderer;
  else root.DropMail22 = renderer;
})(typeof globalThis === 'object' ? globalThis : this, function () {
  'use strict';

  const events = Object.freeze({
    order_recorded: ['Zamówienie przyjęte', 'Dziękujemy za zamówienie!', 'Potwierdzimy płatność lub przygotujemy przesyłkę zgodnie z wybraną metodą płatności.'],
    payment_confirmed: ['Płatność potwierdzona', 'Dziękujemy za płatność!', 'Przygotujemy zamówienie. Po nadaniu prześlemy dane do śledzenia.'],
    shipment_dispatched: ['Paczka nadana', 'Twoja paczka jest w drodze', 'Śledź przesyłkę na stronie przewoźnika, używając podanego numeru.'],
    order_delivered: ['Zamówienie dostarczone', 'Twoje zamówienie zostało dostarczone', 'Sprawdź zawartość przesyłki. Jeśli coś się nie zgadza, skontaktuj się z nami.'],
    order_cancelled: ['Zamówienie anulowane', 'Twoje zamówienie zostało anulowane', 'Jeśli płatność została pobrana, po potwierdzeniu zwrotu otrzymasz osobną wiadomość.'],
    payment_refunded: ['Zwrot środków', 'Zwrot płatności został potwierdzony', 'Sprawdź historię płatności. Czas zaksięgowania zależy od operatora płatności i banku.']
  });
  const visuals = {
    order_recorded: ['✓','Data zamówienia', 'Twoje zamówienie zostało przyjęte do realizacji.'],
    payment_confirmed: ['▤','Data płatności', 'Otrzymaliśmy i zaksięgowaliśmy Twoją płatność.'],
    shipment_dispatched: ['➜','Data nadania', 'Przekazaliśmy zamówienie przewoźnikowi.'],
    order_delivered: ['✓','Data dostawy', 'Twoja przesyłka została doręczona.'],
    order_cancelled: ['×','Data anulowania', 'Zamówienie nie będzie realizowane.'],
    payment_refunded: ['↶','Data zwrotu', 'Środki za zamówienie zostały zwrócone.']
  };
  const date = new Intl.DateTimeFormat('pl-PL', {dateStyle:'short',timeStyle:'short',timeZone:'Europe/Warsaw'});
  const paymentLabels = {paid:'Opłacone', pending:'Oczekuje na płatność', failed:'Płatność nieudana', refunded:'Zwrócono środki'};
  const methodLabels = {blik:'BLIK', transfer:'Przelew', card:'Karta', cod:'Pobranie'};
  const trackingPages = {
    inpost:'https://inpost.pl/sledzenie-przesylek',
    dpd:'https://www.dpd.com/pl/pl/obsluga-klienta/zarzadzaj-przesylka-dpd-polska/'
  };
  const money = new Intl.NumberFormat('pl-PL', {style:'currency', currency:'PLN'});
  const amount = value => Number.isSafeInteger(value) ? money.format(value / 100) : '—';
  const escape = value => String(value ?? '').replace(/[&<>"']/g, char =>
    ({'&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;'})[char]);
  const address = value => /^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$/i.test(value ?? '') ? value : '';
  const phone = value => /^\+?[0-9 ()-]{5,30}$/.test(value ?? '') ? value : '';

  function https(value) {
    try {
      const url = new URL(value);
      if (url.protocol === 'https:' && !url.username && !url.password && !url.port) return url.href;
    } catch {}
    return '';
  }

  // The official InPost partner download page links to this PNG.
  const carrierLogos = {inpost:'https://inpost.pl/sites/default/files/InPost_logotype_2026_white.png'};

  function nextSteps(payload, trackingPage) {
    const awaitingCod = payload.method === 'cod' && payload.payment === 'pending';
    switch (payload.event) {
      case 'order_recorded':
        if (awaitingCod) return 'Przygotujemy przesyłkę. Zapłacisz przy odbiorze. Gdy paczka wyruszy, prześlemy dane do śledzenia.';
        if (payload.payment === 'paid') return 'Płatność jest potwierdzona. Przygotujemy przesyłkę i damy znać po nadaniu.';
        return 'Przygotujemy przesyłkę po potwierdzeniu płatności. Gdy paczka wyruszy, prześlemy dane do śledzenia.';
      case 'shipment_dispatched':
        return (trackingPage ? 'Status sprawdzisz za pomocą przycisku śledzenia.' : 'Sprawdź status przesyłki u przewoźnika, używając numeru śledzenia.') +
          (awaitingCod ? ' Przy odbiorze zapłacisz ' + amount(payload.total) + '.' : '');
      case 'order_delivered':
        return 'Dziękujemy za zakupy! Sprawdź zawartość przesyłki. Jeśli coś się nie zgadza, napisz do nas.' +
          (awaitingCod ? ' Płatność przy odbiorze nadal oczekuje na potwierdzenie rozliczenia.' : '');
      case 'order_cancelled':
        if (payload.payment === 'paid') return 'Płatność za zamówienie została pobrana. Gdy zwrot zostanie potwierdzony, otrzymasz osobną wiadomość.';
        if (payload.payment === 'refunded') return 'Zwrot pobranej płatności został już potwierdzony. Nie musisz podejmować dodatkowych działań.';
        return 'Płatność nie jest wymagana. Nie musisz podejmować żadnych dodatkowych działań.';
      default:
        return events[payload.event][2];
    }
  }

  function render(payload) {
    const revised = payload.render_revision === 2;
    const event = events[payload.event];
    if (!Array.isArray(event)) throw new Error('Unsupported mail event');
    const brand = payload.brand || {};
    const name = brand.name || 'Drop Admin';
    const number = payload.number;
    const items = payload.items || [];
    const images = brand.images || {};
    const color = /^#[0-9a-f]{6}$/i.test(brand.color ?? '') ? brand.color : '#214e40';
    const rgb = color.slice(1).match(/../g).map(part => parseInt(part, 16) / 255)
      .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
    const onColor = rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722 > 0.179 ? '#17212b' : '#ffffff';
    const accent = /^#[0-9a-f]{6}$/i.test(brand.accent ?? '') ? brand.accent : '#e6f4ee';
    const logo = https(brand.logo);
    const email = address(brand.email);
    const telephone = phone(brand.phone);
    const website = https(brand.website);
    const subject = '[TEST] ' + name + ' · ' + event[0] + ' · ' + number;
    const payment = payload.payment === 'pending' && payload.method === 'cod'
      ? 'Płatność przy odbiorze' : paymentLabels[payload.payment] || 'Brak danych';
    const method = methodLabels[payload.method];
    const tracking = payload.event === 'shipment_dispatched' && payload.tracking;
    const carrier = String(payload.carrier ?? '').trim().toLowerCase();
    const trackingPage = tracking && Object.hasOwn(trackingPages, carrier) && trackingPages[carrier];
    const delivered = payload.event === 'order_delivered';
    const awaitingCod = payload.method === 'cod' && payload.payment === 'pending';
    const next = revised ? nextSteps(payload,trackingPage) : event[2];
    const carrierLogo = revised && tracking && Object.hasOwn(carrierLogos,carrier) ? carrierLogos[carrier] : '';
    const costs = revised && delivered ? [['Razem',payload.total]] : [
      ['Produkty', payload.subtotal], ['Dostawa', payload.shipping],
      [revised && payload.method === 'cod' ? 'Opłata za pobranie' : 'Opłata za płatność', payload.fee],
      ...(!revised || payload.discount !== 0 ? [['Rabat', payload.discount == null ? null : -payload.discount]] : []),
      ['Razem', payload.total]
    ];
    if (payload.event === 'payment_refunded') costs.push(['Kwota zwrotu', payload.total]);
    const contacts = [
      email && '<a href="mailto:' + escape(email) + '">' + escape(email) + '</a>',
      telephone && '<a href="tel:' + escape(telephone.replace(/[^+\d]/g,'')) + '">' + escape(telephone) + '</a>',
      website && '<a href="' + escape(website) + '">Strona sklepu</a>'
    ].filter(Boolean);
    const imageStyle = 'display:block;border:0;border-radius:6px;max-width:100%;height:auto;';
    const rows = items.map(item => {
      const image = https(Object.hasOwn(images, item.sku) ? images[item.sku] : '');
      if (revised) {
        const rule = 'border-bottom:1px solid #e3e9e6;';
        return '<tr><td width="64" valign="middle" style="' + rule + 'padding:8px 8px 8px 0">' +
          (image ? '<img src="' + escape(image) + '" width="56" alt="" style="' + imageStyle + '">' : '') +
          '</td><td valign="middle" style="' + rule + 'padding:8px 3px"><strong>' + escape(item.name) +
          '</strong><br>' + escape(item.quantity) + ' × ' + escape(amount(item.unit)) +
          '</td><td align="right" valign="middle" style="' + rule + 'white-space:nowrap;padding-left:8px">' +
          escape(amount(item.quantity * item.unit)) + '</td></tr>';
      }
      return '<tr><td style="padding:10px 0;border-bottom:1px solid #e3e9e6">' +
        (image ? '<img src="' + escape(image) + '" width="64" alt="' + escape(item.name) + '" style="' + imageStyle + 'margin-bottom:6px">' : '') +
        '<strong>' + escape(item.name) + '</strong><br>' + escape(item.quantity) + ' × ' + escape(amount(item.unit)) +
        '</td><td align="right" style="border-bottom:1px solid #e3e9e6;padding-left:8px;white-space:nowrap">' +
        escape(amount(item.quantity * item.unit)) + '</td></tr>';
    }).join('');
    const totals = costs.map(([label, value], index) => {
      const emphasize = revised ? label === 'Razem' : index >= 4;
      const style = emphasize ? (revised ? 'font-weight:bold;font-size:21px;border-top:1px solid #b2c4ba;' : 'font-weight:bold') : '';
      return '<tr><td style="padding:6px 0;' + style + '">' + escape(label) +
        '</td><td align="right" style="' + style + '">' + escape(amount(value)) + '</td></tr>';
    }).join('');
    const [icon,dateLabel,intro] = visuals[payload.event];
    const occurred = Date.parse(payload.occurred_at);
    const occurredText = Number.isFinite(occurred) ? date.format(occurred) : '';
    const cancelled = payload.event === 'order_cancelled';
    const refund = payload.event === 'payment_refunded';
    const progress = !cancelled && !refund;
    const shipped = ['shipped','delivered'].includes(payload.fulfillment);
    const trackLabel = trackingPage ? 'Śledź przesyłkę' : '';
    const review = payload.event === 'order_delivered' && https(brand.review);
    const support = payload.event === 'order_delivered' && (email ? 'mailto:' + email : website);
    const action = trackingPage || (revised ? support || review : review || support);
    const actionLabel = trackLabel || (action === review ? 'Oceń zakupy' : 'Skontaktuj się z nami');
    const summaryLines = [
      ['Numer zamówienia', number],
      ...(occurredText ? [[dateLabel,occurredText]] : []),
      ...(tracking ? [['Przewoźnik',payload.carrier],['Numer śledzenia',tracking]] : []),
      ...(refund ? [['Kwota zwrotu',amount(payload.total)]] : [])
    ].map(([label,value]) => '<tr><td align="right" style="padding:3px 6px">' + escape(label) +
      ':</td><td style="padding:3px 6px"><strong>' + escape(value) + '</strong></td></tr>').join('');
    const stages = [
      ['Przyjęte',true,'✓'], ['Płatność',payload.payment === 'paid','▤'],
      ['Wysyłka',shipped,'➜'], ['Dostawa',payload.fulfillment === 'delivered','✓']
    ];
    const stepCells = stages.map(([label,active,mark],index) => '<td class="step-cell" align="center" width="25%" style="padding:6px 1px;color:' +
      (active ? color : '#58635e') + '"><span class="step" style="display:inline-block;width:25px;height:25px;line-height:25px;border:1px solid ' +
      (active ? color : '#bfcac4') + ';border-radius:50%;background:' + (active ? color : '#f3f5f4') +
      ';color:' + (active ? onColor : '#58635e') + '">' + (active ? '✓' : mark) +
      '</span><br><span style="font-size:11px">' + escape(label) + '<br>' + (active ? 'Zakończono' : revised && awaitingCod && index === 1 ? 'Przy odbiorze' : 'Oczekuje') +
      '</span></td>').join('');
    const segments = stages.map(([,active]) => '<td width="25%" height="3" bgcolor="' +
      (active ? color : '#dfe7e2') + '" style="height:3px;font-size:0">&nbsp;</td>').join('');
    const stepBar = progress ? '<table aria-label="Postęp zamówienia" width="100%" cellspacing="0" style="margin:15px 0"><tr>' +
      segments + '</tr><tr>' + stepCells + '</tr></table>' : '';
    const actionButton = action ? '<table role="presentation" align="center" cellspacing="0" style="margin:18px auto"><tr><td bgcolor="' +
      color + '" style="border-radius:6px"><a href="' + escape(action) + '" style="display:inline-block;padding:11px 22px;color:' +
      onColor + ';font-weight:bold;text-decoration:none">' + escape(actionLabel) + '</a></td></tr></table>' : '';
    const productTable = payload.event === 'order_recorded' || payload.event === 'shipment_dispatched';
    const brandBlock = (logo ? '<img src="' + escape(logo) + '" width="80" alt="" style="' + imageStyle + 'margin-bottom:5px">' : '') + escape(name);
    const css = '<style>@media(prefers-color-scheme:dark){body,.canvas{background:#121916!important;color:#eaf0ec!important}' +
      '.sheet{background:#19221d!important;color:#eaf0ec!important}.soft,.notice{background:#28382f!important}' +
      ' .sheet a{color:inherit}.sheet td[bgcolor] a{color:inherit}.sheet .step{border-color:#9bb4a6!important}.step-cell,.title-icon{color:#c7e4d3!important}}</style>';
    const html = '<!doctype html><html lang="pl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">' +
      '<meta name="color-scheme" content="light dark"><meta name="supported-color-schemes" content="light dark">' + css +
      '</head><body style="margin:0;background:#f3f5f4;color:#17212b;font:15px Arial,sans-serif">' +
      '<table class="canvas" role="presentation" width="100%" cellspacing="0"><tr><td align="center" style="padding:14px 8px">' +
      '<table class="sheet" role="presentation" width="100%" cellspacing="0" style="max-width:600px;background:white;border:1px solid #dfe7e2;border-radius:12px;overflow:hidden">' +
      '<tr><td style="padding:15px 20px;background:' + color + ';color:' + onColor + '"><table role="presentation" width="100%" cellspacing="0"><tr>' +
      '<td style="font-size:22px;font-weight:bold">' + brandBlock + '</td><td align="right" style="font-size:11px;max-width:155px">' +
      escape(brand.tagline) + '</td></tr></table></td></tr><tr><td style="padding:18px 22px;line-height:1.55">' +
      '<p align="center" style="font-size:12px;margin:0">Wiadomość testowa</p><p class="title-icon" align="center" aria-hidden="true" style="margin:8px 0;font-size:24px;font-weight:bold;color:' +
      (cancelled ? '#b9252b' : color) + '"><span style="display:inline-block;width:37px;height:37px;line-height:37px;border:2px solid currentColor;border-radius:50%">' +
      escape(icon) + '</span></p><h1 align="center" style="font-size:24px;line-height:1.2;margin:5px 0">' +
      escape(event[1]) + '</h1><p align="center" style="margin:5px 0 16px">' + escape(intro) + '</p>' +
      '<table class="soft" aria-label="Dane zdarzenia" width="100%" cellspacing="0" style="background:#f3f5f4;border-radius:7px;padding:8px;font-size:13px">' +
      summaryLines + '</table>' +
      (carrierLogo ? '<p align="center" style="margin:8px 0"><img width="100" alt="InPost" src="' + carrierLogo +
       '" style="width:100px;height:auto"></p>' : '') + stepBar + (revised && delivered ? '' : actionButton) +
      (productTable ? '<h2 style="font-size:17px">Zamówione produkty</h2><table aria-label="Pozycje" width="100%" cellspacing="0">' + rows + '</table>' : '') +
      '<h2 style="font-size:17px">Rozliczenie zamówienia</h2><table aria-label="Koszty" width="100%" cellspacing="0" style="font-size:14px">' +
      totals + '</table><p style="font-size:13px"><strong>Status płatności:</strong> ' +
      escape(payment + (method ? ' · ' + method : '')) + '</p>' +
      '<div class="notice" style="background:' + (cancelled ? '#fcecea' : accent) + ';padding:11px 14px;margin-top:16px;border-radius:8px">' +
      '<h2 style="font-size:16px;margin:0 0 4px"><span aria-hidden="true">ⓘ</span> Co dalej?</h2>' +
      '<p style="margin:0">' + escape(next) + '</p></div>' + (revised && delivered ? actionButton : '') + '</td></tr><tr><td align="center" style="padding:12px 18px;font-size:12px;border-top:1px solid #dfe7e2">' +
      (contacts.length ? '<strong>Masz pytania? Skontaktuj się z nami.</strong><br>' + contacts.join(' · ') + '<br>' : '') +
      'Zespół ' + escape(name) + '</td></tr></table></td></tr></table></body></html>';
    const text = [
      'Wiadomość testowa z Drop Admin.', event[1], 'Numer zamówienia: ' + number,
      ...(occurredText ? [dateLabel + ': ' + occurredText] : []),
      'Status płatności: ' + payment + (method ? ' · ' + method : ''),
      ...(tracking ? ['Przewoźnik: ' + (payload.carrier || ''), 'Numer śledzenia: ' + tracking, trackingPage] : []),
      '', 'Rozliczenie zamówienia', ...((revised && delivered ? [] : items).map(item => item.name + ' × ' + item.quantity + ' — ' + amount(item.quantity * item.unit))),
      ...costs.map(([label, value]) => label + ': ' + amount(value)), ...(review && !revised ? ['Oceń zakupy: ' + review] : []), '', 'Co dalej?', next,
      ...(revised && delivered && action ? [actionLabel + ': ' + action] : []),
      '', 'Zespół ' + name, email, telephone, website
    ].filter(line => line !== false && line != null).join('\n').trimEnd();
    return {subject, text, html};
  }

  return {events, render};
});
