// The offline snapshot and the live page share the same chart and controls.
const updateUsageHistory = (() => {
  const get = id => document.getElementById(id);
  const element = (tag, text) => {
    const node = document.createElement(tag);
    node.textContent = text;
    return node;
  };
  const modelSelect = get('usage-model'), daySelect = get('usage-day'), metric = get('usage-metric');
  const full = new Intl.NumberFormat();
  const short = new Intl.NumberFormat(undefined, {notation:'compact', maximumFractionDigits:1});
  const colors = ['#c8ef96','#70c8c2','#e3aa76','#ad9fed','#e393ba','#85b3ee','#dec96c'];
  let data, models, hourly = false, model = null, day;

  function interval(useHours, selectedDay = day) {
    hourly = useHours;
    day = selectedDay;
    render();
  }
  function render() {
    get('daily').setAttribute('aria-pressed', String(!hourly));
    get('hourly').setAttribute('aria-pressed', String(hourly));
    get('day-label').hidden = !hourly;
    daySelect.value = day;
    const selected = model === null ? models : [model];
    const dayIndex = data.days.findIndex(d => d.date === day);
    const labels = hourly ? data.days[dayIndex].hours : data.days.map(d => d.date);
    const dates = new Map(data.days.map((d, i) => [d.date, i]));
    const buckets = labels.map(() => new Map());
    const net = metric.value === 'net';
    for (const [date, hour, name, all, fresh] of data.points) {
      if ((hourly && date !== day) || (model !== null && name !== model)) continue;
      const bucket = buckets[hourly ? hour : dates.get(date)];
      bucket.set(name, (bucket.get(name) || 0) + (net ? fresh : all));
    }
    const sums = buckets.map(b => [...b.values()].reduce((a, n) => a + n, 0));
    const total = sums.reduce((a, n) => a + n, 0);
    const peak = Math.max(0, ...sums);
    const magnitude = 10 ** Math.floor(Math.log10(peak || 1));
    const ceiling = Math.ceil(peak / magnitude) * magnitude || 1;
    get('usage-total').textContent = full.format(total) + ' tokens';
    get('usage-range').textContent = (hourly ? day : labels[0] + ' – ' + labels[labels.length-1]) +
      ' · local time · ' + (net ? 'excluding cache reads' : 'including cache reads');
    const ticks = get('usage-ticks');
    ticks.replaceChildren(...[ceiling, ceiling/2, 0].map(n => element('span', short.format(n))));
    const bars = get('usage-bars'), legend = get('usage-legend'), readout = get('usage-readout');
    bars.replaceChildren(); legend.replaceChildren();
    const color = name => colors[models.indexOf(name) % colors.length];
    const table = get('usage-table');
    table.replaceChildren();
    const head = table.createTHead().insertRow();
    for (const label of [hourly ? 'Hour' : 'Date', 'Total', ...selected]) head.append(element('th', label));
    const body = table.createTBody();
    for (const [i, label] of labels.entries()) {
      const bar = element('button', '');
      bar.type = 'button'; bar.className = 'bar';
      const description = [label + ' · ' + full.format(sums[i]) + ' tokens'];
      const row = body.insertRow();
      row.append(element('th', label), element('td', full.format(sums[i])));
      for (const name of selected) {
        const value = buckets[i].get(name) || 0;
        row.append(element('td', full.format(value)));
        if (!value) continue;
        const piece = element('span', '');
        piece.style.height = (100 * value / ceiling) + '%';
        piece.style.backgroundColor = color(name);
        bar.append(piece);
        description.push(name + ' ' + full.format(value));
      }
      const text = description.join(' · ');
      bar.title = text;
      bar.setAttribute('aria-label', text + (hourly ? '' : '. Show hourly breakdown.'));
      const inspect = () => { readout.textContent = text; };
      bar.onfocus = bar.onmouseenter = inspect;
      bar.onclick = hourly ? inspect : () => { interval(true, label); get('hourly').focus(); };
      bars.append(bar);
    }
    const axis = get('usage-axis');
    const positions = [...new Set([0, Math.floor((labels.length-1)/2), labels.length-1])];
    axis.replaceChildren(...positions.map(i => element('span', hourly ? labels[i] : labels[i].slice(5))));
    for (const name of selected) {
      const item = element('span', ''), swatch = element('i', '');
      swatch.style.backgroundColor = color(name);
      const count = buckets.reduce((sum, b) => sum + (b.get(name) || 0), 0);
      item.append(swatch, document.createTextNode(name + ' '), element('b', full.format(count)));
      legend.append(item);
    }
    readout.textContent = !total ? 'No dated usage recorded for this selection.' :
      hourly ? 'Point to an hour for its model breakdown.' : 'Select a day to see its hourly breakdown.';
    const undated = data.undated.filter(([name]) => model === null || name === model)
        .map(([name, all, fresh]) => name + ' ' + full.format(net ? fresh : all));
    get('usage-coverage').textContent = [...(undated.length ? ['Outside the plot · session totals without a timestamp: ' + undated.join(', ')] : []), ...data.warnings].join(' · ');
  }
  get('daily').onclick = () => interval(false);
  get('hourly').onclick = () => interval(true);
  daySelect.onchange = () => interval(true, daySelect.value);
  modelSelect.onchange = () => { model = modelSelect.selectedIndex ? modelSelect.value : null; render(); };
  metric.onchange = render;
  return function update(next) {
    data = next;
    models = [...new Set([...data.points.map(p => p[2]), ...data.undated.map(p => p[0])])].sort();
    if (!models.includes(model)) model = null;
    modelSelect.replaceChildren(new Option('All models'), ...models.map(name => new Option(name,name)));
    if (model !== null) modelSelect.selectedIndex = models.indexOf(model) + 1;
    daySelect.replaceChildren(...data.days.slice().reverse().map(d => new Option(d.date,d.date)));
    if (!data.days.some(d => d.date === day)) day = data.points.length ? data.points[data.points.length-1][0] : data.days[data.days.length-1].date;
    render();
  };
})();
updateUsageHistory(JSON.parse(document.getElementById('usage-data').textContent));
