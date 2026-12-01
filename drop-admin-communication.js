(function () {
  'use strict';
  const $ = id => document.getElementById(id);
  const mail = window.DropMail22;
  const states = {
    queued:'W kolejce', sending:'Wysyłanie', retry:'Oczekuje na ponowienie',
    sent:'Przyjęta przez Resend', failed:'Wysyłka nieudana'
  };
  const deliveryLabels = {
    pending:'Oczekuje na potwierdzenie dostarczenia',delivered:'Dostarczona',
    failed:'Błąd dostarczenia',unknown:'Brak potwierdzenia dostarczenia'
  };
  window.dropMailDeliveryLabel = entry => deliveryLabels[entry.delivery_state] ||
    (entry.status === 'sent' ? 'Brak danych o dostarczeniu' : '—');
  const labels = {
    quota_http_401:'Resend odrzucił klucz podczas sprawdzania limitu.',
    quota_http_403:'Klucz Resend nie pozwala sprawdzić limitu.',
    quota_unverified:'Brak potwierdzenia bezpłatnego limitu.',
    quota_exhausted:'Wyczerpano bezpłatny limit Resend.',
    lease_expired:'Przerwano poprzednią próbę.'
  };
  const date = value => new Date(value).toLocaleString('pl-PL');
  const icons = ['✓','▤','➜','✓','×','↶'];
  const fallbackColor = '#123e30';

  function showPreview(frame, payload) {
    const {html} = mail.render(payload);
    const policy = '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src https:; style-src \'unsafe-inline\'; form-action \'none\'">';
    frame.srcdoc = html.replace('<head>', '<head>' + policy).replace(/ href="[^"]*"/g, '');
  }
  window.showDropMailPreview = showPreview;

  function appendCells(row, values) {
    for (const value of values) {
      const td = document.createElement('td');
      td.textContent = value;
      row.append(td);
    }
  }

  window.createDropCommunication = function ({request, sendMail, openOrder, sessionExpired}) {
    const panel = $('communication'), store = $('communicationStore'), form = $('communicationForm');
    const eventFilter = $('communicationEventFilter'), statusFilter = $('communicationStatusFilter');
    const alert = $('communicationAlert'), errorsButton = $('communicationErrors');
    const status = $('communicationStatus'), history = $('communicationHistory'), frame = $('communicationPreview');
    const example = $('communicationExample'), testButton = $('communicationTest'), testStatus = $('communicationTestStatus');
    const fields = ['brand_name','order_prefix','tagline','color','accent','email','phone','website','review_url','logo','images'];
    const checkboxes = new Map(), templateButtons = new Map(), versions = {2:'2.0',3:'2.1',4:'2.2'};
    const tabs = [...$('communicationTabs').querySelectorAll('button')];
    const views = [...panel.querySelectorAll('[data-communication-view]')];
    let config, revision = 0, cycle = 0, timer, examples = [], previewRequest = 0, historyRequest = 0;
    let activeTab = 'templates', activeEvent = 'order_recorded';
    for (const [index, [event, [label]]] of Object.entries(mail.events).entries()) {
      eventFilter.add(new Option(label,event));
      const row = document.createElement('label'), box = document.createElement('input');
      box.type = 'checkbox';
      row.append(box, ' ' + label);
      $('communicationEvents').append(row);
      checkboxes.set(event, box);
      box.onchange = updateTemplateBadges;

      const button = document.createElement('button'), title = document.createElement('span'), tag = document.createElement('small');
      button.type = 'button';
      title.textContent = icons[index] + '  ' + label;
      button.append(title,tag);
      button.onclick = () => {
        activeEvent = event;
        loadExamples();
      };
      $('communicationTemplateList').append(button);
      templateButtons.set(event,{button,tag});
    }

    function updateTemplateBadges() {
      for (const [event, {button,tag}] of templateButtons) {
        button.setAttribute('aria-pressed',String(event === activeEvent));
        tag.textContent = checkboxes.get(event).checked ? 'Włączone' : 'Wyłączone';
      }
    }

    function values() {
      const settings = Object.fromEntries(fields.map(key => [key,form.elements[key].value.trim()]));
      settings.images = Object.fromEntries(settings.images.split('\n').map(line => line.trim()).filter(Boolean)
        .map(line => {
          const [sku,url,extra] = line.split(/\s+/);
          if (!url || extra) throw new Error('Każde zdjęcie wymaga SKU i jednego adresu HTTPS.');
          return [sku,url];
        }));
      settings.automatic = [...checkboxes].filter(([,box]) => box.checked).map(([event]) => event);
      return settings;
    }

    function render() {
      const found = examples.find(item => item.order_id === example.value);
      testButton.disabled = !found;
      if (!config) return;
      if (found) {
        showPreview(frame,found.template_data);
        return;
      }
      try {
        const s = values(), garden = store.value === 'gardenpro', event = activeEvent;
        showPreview(frame, {
          event, render_revision:2, number:(config.order_prefix || 'OR') + '-000123',
          brand:{name:s.brand_name,color:s.color,accent:s.accent,tagline:s.tagline,review:s.review_url,
            email:s.email || config.fallback_email,phone:s.phone,website:s.website,logo:s.logo,images:s.images},
          items:[{sku:garden ? 'gp-5' : 'plus',name:garden ? 'Zraszacz GardenPro' : 'CleanPro Plus',quantity:1,unit:22900}],
          subtotal:22900, shipping:2000, fee:500, discount:1000, total:24400, carrier:'InPost', tracking:'1234567890',
          occurred_at:'2026-01-23T09:24:00Z',
          fulfillment: event === 'order_delivered' ? 'delivered' : event === 'shipment_dispatched' ? 'shipped' : 'new',
          payment:event === 'payment_refunded' ? 'refunded' : ['order_recorded','order_cancelled'].includes(event) ? 'pending' : 'paid',
          method:'transfer'
        });
      } catch (error) {
        status.textContent = error.message;
      }
    }

    async function loadExamples() {
      const current = ++previewRequest, id = store.value, event = activeEvent;
      examples = [];
      example.replaceChildren(new Option('Przykładowy podgląd',''));
      testStatus.textContent = '';
      updateTemplateBadges();
      render();
      if (!config) return;
      try {
        const items = await request('/rest/v1/rpc/drop_communication_examples','POST',{p_store_id:id,p_event:event});
        if (current !== previewRequest) return;
        examples = items;
        for (const item of items) example.add(new Option(item.order_number,item.order_id));
      } catch (error) {
        if (current === previewRequest && !sessionExpired(error)) status.textContent = 'Nie udało się pobrać zdarzeń do podglądu.';
      }
    }

    async function updateHistory() {
      const current = ++historyRequest, id = store.value;
      if (!id || !panel.open) return;
      try {
        const rows = await request('/rest/v1/rpc/drop_communication_history_filtered','POST',{
          p_store_id:id,p_event:eventFilter.value || null,p_status:statusFilter.value || null
        });
        if (current !== historyRequest || id !== store.value || !panel.open) return;
        history.replaceChildren();
        for (const row of rows) {
          const tr = document.createElement('tr');
          appendCells(tr, [
            row.order_number, mail.events[row.event]?.[0] || row.event, states[row.status] || row.status,
            row.recipient, date(row.sent_at || row.queued_at), window.dropMailDeliveryLabel(row) +
              (row.delivered_at ? ' · ' + date(row.delivered_at) : ''), row.attempts,
            labels[row.last_error] || row.last_error || (row.delivery_state === 'failed' ? row.delivery_event : '—'),
            versions[row.template_version] || '—'
          ]);
          const td = document.createElement('td'), details = document.createElement('button');
          details.type = 'button';
          details.textContent = 'Szczegóły';
          details.onclick = () => openOrder(row.order_id).catch(error => {
            if (!sessionExpired(error)) status.textContent = 'Nie udało się otworzyć zamówienia.';
          });
          td.append(details);
          if (row.can_retry) {
            const retry = document.createElement('button');
            retry.type = 'button';
            retry.textContent = 'Ponów';
            retry.onclick = () => sendAction(row.order_id,row.event,'retry',retry,status);
            td.append(' ',retry);
          }
          tr.append(td);
          history.append(tr);
        }
        $('communicationEmpty').hidden = rows.length > 0;
      } catch (error) {
        if (current === historyRequest && !sessionExpired(error)) status.textContent = 'Nie udało się pobrać historii wysyłek.';
      }
    }

    async function updateStats() {
      const id = store.value, current = revision;
      if (!id) return;
      try {
        const entries = await request('/rest/v1/rpc/drop_communication_delivery_stats','POST',{p_store_id:id});
        if (current !== revision || id !== store.value) return;
        const count = field => entries.reduce((sum,item) => sum + Number(item[field] || 0),0);
        const errors = count('failed') + count('delivery_failed'), stalled = count('stalled');
        const notification = [
          errors ? 'Błędy wysyłki lub dostarczenia: ' + errors + '.' : '',
          stalled ? 'Wiadomości gotowe od ponad 2 minut: ' + stalled + '.' : ''
        ].filter(Boolean).join(' ');
        alert.textContent = notification ? 'Komunikacja · ' + (store.selectedOptions[0]?.textContent || id) + ' · ' + notification : '';
        alert.hidden = !notification;
        errorsButton.hidden = !errors;
        if (!panel.open || activeTab !== 'stats') return;
        const metrics = [['total','Razem'],['active','W kolejce'],['sent','Przyjęte przez Resend'],
          ['delivered','Dostarczone'],['failed','Błędy wysyłki'],['delivery_failed','Błędy dostarczenia']];
        const cards = $('communicationStats'), rows = $('communicationStatsRows');
        cards.replaceChildren();
        rows.replaceChildren();
        for (const [field,label] of metrics) {
          const card = document.createElement('div'), value = document.createElement('strong');
          card.className = 'kpi';
          value.textContent = count(field);
          card.append(label,value);
          cards.append(card);
        }
        for (const [event,[label]] of Object.entries(mail.events)) {
          const values = entries.find(entry => entry.event === event), row = document.createElement('tr');
          appendCells(row,[label,...metrics.map(([field]) => values?.[field] ?? 0)]);
          rows.append(row);
        }
      } catch (error) {
        if (current === revision && !sessionExpired(error)) status.textContent = 'Nie udało się pobrać statystyk.';
      }
    }

    function refreshActive() {
      if (activeTab === 'history') return updateHistory();
      if (activeTab === 'stats') return updateStats();
    }

    function changeTab(tab) {
      activeTab = tab;
      for (const button of tabs) button.setAttribute('aria-pressed',String(button.dataset.tab === tab));
      for (const view of views) view.hidden = view.dataset.communicationView !== tab;
      if (tab === 'templates') render();
      refreshActive();
    }
    for (const button of tabs) button.onclick = () => changeTab(button.dataset.tab);

    async function load() {
      const current = ++revision, id = store.value;
      previewRequest++;
      historyRequest++;
      config = null;
      form.hidden = true;
      frame.removeAttribute('srcdoc');
      history.replaceChildren();
      $('communicationStats').replaceChildren();
      $('communicationStatsRows').replaceChildren();
      $('communicationEmpty').hidden = true;
      testButton.disabled = true;
      if (!id) return;
      status.textContent = 'Pobieranie konfiguracji…';
      try {
        const settings = await request('/rest/v1/rpc/drop_communication_settings','POST',{p_store_id:id});
        if (current !== revision) return;
        if (!settings) throw new Error('Missing store settings');
        config = settings;
        for (const field of fields) form.elements[field].value = field === 'images'
          ? Object.entries(config.images).map(([sku,url]) => sku + ' ' + url).join('\n')
          : config[field] || (field === 'color' ? fallbackColor : '');
        form.elements.order_prefix.readOnly = ['cleanpro','gardenpro'].includes(id);
        form.elements.email.placeholder = config.fallback_email || '';
        for (const [event,box] of checkboxes) box.checked = config.automatic.includes(event);
        form.hidden = false;
        status.textContent = '';
        await loadExamples();
      } catch (error) {
        if (current === revision && !sessionExpired(error)) status.textContent = 'Nie udało się pobrać konfiguracji.';
      }
      if (current === revision) await refreshActive();
    }

    form.onsubmit = async event => {
      event.preventDefault();
      if (!config) return;
      const current = revision, id = store.value, buttons = [...form.querySelectorAll('[type=submit]')];
      const invalid = fields.map(field => form.elements[field]).find(field => !field.validity.valid);
      if (invalid) {
        changeTab('settings');
        invalid.reportValidity();
        return;
      }
      for (const button of buttons) button.disabled = true;
      let settings;
      try {
        settings = values();
        await request('/rest/v1/rpc/drop_save_communication','POST',{
          p_store_id:id,p_revision:config.revision,p_settings:settings
        });
        if (current !== revision) return;
        await load();
        if (store.value === id && config) status.textContent = 'Konfiguracja zapisana.';
      } catch (error) {
        if (current === revision && !sessionExpired(error)) status.textContent = !settings ? error.message :
          error.status === 409 ? 'Konfiguracja zmieniła się. Wczytaj sklep ponownie.' : 'Sprawdź dane i spróbuj ponownie.';
      } finally {
        for (const button of buttons) button.disabled = false;
      }
    };
    store.onchange = () => { load(); updateStats(); };
    eventFilter.onchange = statusFilter.onchange = updateHistory;
    errorsButton.onclick = () => {
      eventFilter.value = '';
      statusFilter.value = 'errors';
      panel.open = true;
      changeTab('history');
    };
    panel.ontoggle = () => { if (panel.open) load(); };
    $('communicationRefresh').onclick = updateHistory;
    example.onchange = () => { testStatus.textContent = ''; render(); };

    async function sendAction(id,event,action,button,feedback) {
      const current = revision;
      button.disabled = true;
      feedback.textContent = 'Przetwarzanie wiadomości…';
      try {
        await sendMail(id,event,action);
        const entries = await request('/rest/v1/rpc/drop_order_mail_history_with_delivery','POST',{p_order_id:id});
        if (current !== revision) return;
        const entry = entries.find(item => item.event === event), last = entry?.attempts.at(-1)?.error_code;
        feedback.textContent = (states[entry?.status] || 'Odśwież historię, aby sprawdzić wynik.') +
          (last ? ' · ' + (labels[last] || last) : '');
        await refreshActive();
      } catch (error) {
        if (current === revision && !sessionExpired(error)) feedback.textContent =
          error.status === 409 ? 'Tego wpisu nie można ponowić.' : 'Nie udało się potwierdzić wyniku. Sprawdź historię.';
      } finally {
        if (button === testButton) testButton.disabled = !examples.some(item => item.order_id === example.value);
        else button.disabled = false;
      }
    }
    testButton.onclick = () => {
      if (examples.some(item => item.order_id === example.value)) sendAction(example.value,activeEvent,'enqueue',testButton,testStatus);
    };

    function start() {
      clearTimeout(timer);
      const run = ++cycle;
      async function tick() {
        try {
          if (!document.hidden) {
            await updateStats();
            if (run === cycle && panel.open && activeTab === 'history') await updateHistory();
          }
        } finally {
          if (run === cycle) timer = setTimeout(tick,30000);
        }
      }
      timer = setTimeout(tick,1000);
    }

    return {
      start,
      setStores(stores) {
        store.replaceChildren(...stores.map(item => new Option(item.name,item.id)));
        if (panel.open) load();
      },
      clear() {
        cycle++;
        revision++;
        previewRequest++;
        historyRequest++;
        clearTimeout(timer);
        store.replaceChildren();
        history.replaceChildren();
        frame.removeAttribute('srcdoc');
        panel.open = false;
        form.hidden = true;
        status.textContent = '';
        alert.hidden = errorsButton.hidden = true;
        config = null;
      }
    };
  };
})();
