import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  cardCharges,
  cardTotals,
  escapeHtml,
  chargeDay,
  formatPeso,
  handleCard,
  manilaMonth,
  newestFirst,
  statementPeriod,
  currentPeriodEnd,
  parseRange,
} from '../src/card.js';

const env = { TURSO_URL: 'libsql://petsa-x.turso.io', TURSO_TOKEN: 'secret' };
const TOKEN = 'a'.repeat(43);
const JCB = 'jcb';

const cell = (v) =>
  v === null
    ? { type: 'null' }
    : typeof v === 'number'
      ? { type: 'integer', value: `${v}` }
      : { type: 'text', value: v };
const result = (rows) => {
  const cols = Object.keys(rows[0] ?? {}).map((name) => ({ name }));
  return {
    type: 'ok',
    response: {
      type: 'execute',
      result: { cols, rows: rows.map((r) => cols.map((c) => cell(r[c.name]))) },
    },
  };
};

const item = (o) => ({
  parent_id: null,
  account_id: null,
  paid_from_account_id: null,
  is_collection: 0,
  paid_at: null,
  charged_at: null,
  due_day: null,
  note: null,
  status: 'planned',
  ...o,
});

const december = [
  item({ id: 'netflix', name: 'Netflix', amount_cents: 80000, account_id: JCB, status: 'charged', charged_at: 1796083200 }),
  item({ id: 'manulife', name: 'Manulife', amount_cents: 540000, account_id: JCB }),
  item({ id: 'rent', name: 'Rent', amount_cents: 2500000, account_id: 'bpi', status: 'paid' }),
  // A collection on the card: its sub-expenses are the card's, not it.
  item({ id: 'meds', name: 'Meds', amount_cents: 1030500, account_id: JCB, is_collection: 1 }),
  item({ id: 'vitc', name: 'Vit C <b>', amount_cents: 20000, parent_id: 'meds' }),
  item({ id: 'milk', name: 'Milk', amount_cents: 100000, parent_id: 'meds' }),
  item({ id: 'milk2l', name: 'milk 2L', amount_cents: 25000, parent_id: 'milk', status: 'paid', paid_at: 1796169600 }),
  // Sub-expense on another account inside the card's collection.
  item({ id: 'cash', name: 'cash thing', amount_cents: 500, parent_id: 'meds', account_id: 'cash' }),
  // Planned on BPI but actually paid with the card.
  item({ id: 'grab', name: 'Grab', amount_cents: 30000, account_id: 'bpi', status: 'paid', paid_from_account_id: JCB }),
];

/** Fake Turso: answers by what each statement selects; records calls. */
function fakeTurso({ cards = [{ id: JCB, name: 'JCB' }], months, items = december, byMonth } = {}) {
  const calls = [];
  const monthRows = months ?? [
    { id: 'm11', year_month: '2026-11' },
    { id: 'm12', year_month: '2026-12' },
    { id: 'm01', year_month: '2027-01' },
  ];
  const impl = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push({ url, headers: init.headers, body });
    const results = body.requests
      .filter((r) => r.type === 'execute')
      .map(({ stmt }) => {
        if (stmt.sql.includes('FROM card_shares')) {
          return result(stmt.args[0].value === TOKEN ? cards : []);
        }
        if (stmt.sql.includes('FROM months')) return result(monthRows);
        if (stmt.sql.includes('FROM items')) {
          if (byMonth) {
            const ids = stmt.args.map((a) => a.value);
            return result(Object.entries(byMonth)
              .filter(([id]) => ids.includes(id))
              .flatMap(([id, rows]) => rows.map((r) => ({ ...r, month_id: id }))));
          }
          return result(stmt.args[0].value === 'm12' ? items : []);
        }
        throw new Error(`unexpected SQL ${stmt.sql}`);
      });
    return new Response(JSON.stringify({ baton: null, results }), { status: 200 });
  };
  return { impl, calls };
}

const get = (path = `/card/${TOKEN}`) =>
  new Request(`https://petsa.pages.dev${path}`);
const DEC_7 = new Date('2026-12-07T04:00:00Z');

test('shows the card\'s charges for the current Manila month', async () => {
  const turso = fakeTurso();
  const res = await handleCard(get(), env, TOKEN, turso.impl, DEC_7);
  assert.equal(res.status, 200);
  const page = await res.text();
  assert.match(page, /<title>JCB · December 2026<\/title>/);
  for (const name of ['Netflix', 'Manulife', 'milk 2L', 'Grab']) {
    assert.ok(page.includes(name), name);
  }
  assert.ok(!page.includes('Rent'), 'other cards stay out');
  assert.ok(!page.includes('cash thing'), 'sub-expense on another account');
  assert.ok(!page.includes('>Meds<'), 'the collection itself is not a charge');
  // Names are escaped.
  assert.ok(page.includes('Vit C &lt;b&gt;'));
  // To settle: Netflix; paid: milk 2L + Grab; not charged: Manulife + Vit C.
  assert.ok(page.includes('₱800.00'));
  assert.ok(page.includes('₱550.00'));
  assert.ok(page.includes('₱5,600.00'));
  // Month links.
  assert.ok(page.includes('href="?m=2026-11"'));
  assert.ok(page.includes('href="?m=2027-01"'));
  // The token is only sent to Turso as a bound argument.
  const [first] = turso.calls;
  assert.equal(first.headers.Authorization, 'Bearer secret');
  assert.ok(!first.body.requests[0].stmt.sql.includes(TOKEN));
});

test('another month can be picked', async () => {
  const turso = fakeTurso();
  const res = await handleCard(get(`/card/${TOKEN}?m=2026-11`), env, TOKEN, turso.impl, DEC_7);
  const page = await res.text();
  assert.match(page, /JCB · November 2026/);
  assert.match(page, /Nothing on this card this month/);
  assert.equal(turso.calls[1].body.requests[0].stmt.args[0].value, 'm11');
});

test('an unknown or malformed month falls back to the current one', async () => {
  for (const m of ['2030-01', '2026-13', 'x\' OR 1=1']) {
    const turso = fakeTurso();
    const res = await handleCard(get(`/card/${TOKEN}?m=${encodeURIComponent(m)}`), env, TOKEN, turso.impl, DEC_7);
    assert.match(await res.text(), /December 2026/, m);
  }
});

test('a wrong, turned-off or malformed link is a plain 404', async () => {
  const turso = fakeTurso();
  const wrong = 'b'.repeat(43);
  let res = await handleCard(get(`/card/${wrong}`), env, wrong, turso.impl, DEC_7);
  assert.equal(res.status, 404);
  assert.ok(!(await res.text()).includes('JCB'));

  res = await handleCard(get('/card/short'), env, 'short', turso.impl, DEC_7);
  assert.equal(res.status, 404);
  assert.equal(turso.calls.length, 1, 'malformed links never reach Turso');
});

test('the page is private and read-only', async () => {
  const turso = fakeTurso();
  const res = await handleCard(get(), env, TOKEN, turso.impl, DEC_7);
  assert.equal(res.headers.get('Cache-Control'), 'no-store');
  assert.equal(res.headers.get('Referrer-Policy'), 'no-referrer');
  assert.match(res.headers.get('X-Robots-Tag'), /noindex/);
  assert.match(res.headers.get('Content-Security-Policy'), /default-src 'none'/);

  const post = new Request(`https://petsa.pages.dev/card/${TOKEN}`, { method: 'POST' });
  assert.equal((await handleCard(post, env, TOKEN, turso.impl)).status, 405);
  // Only SELECTs are ever sent.
  for (const call of turso.calls) {
    for (const r of call.body.requests.filter((r) => r.type === 'execute')) {
      assert.match(r.stmt.sql.trim(), /^SELECT/);
    }
  }
});

test('fails closed when not configured', async () => {
  const res = await handleCard(get(), {}, TOKEN, async () => {
    throw new Error('should not fetch');
  });
  assert.equal(res.status, 500);
});

test('a Turso error shows a retry page, not details', async () => {
  const res = await handleCard(get(), env, TOKEN, async () =>
    new Response('boom secret', { status: 500 }), DEC_7);
  assert.equal(res.status, 502);
  assert.ok(!(await res.text()).includes('secret'));
});

test('helpers', () => {
  assert.equal(formatPeso(123456), '₱1,234.56');
  assert.equal(escapeHtml('<a href="x">\'&'), '&lt;a href=&quot;x&quot;&gt;&#39;&amp;');
  // 23:30 UTC on Nov 30 is already December in Manila.
  assert.equal(manilaMonth(new Date('2026-11-30T23:30:00Z')), '2026-12');
  const charges = cardCharges(december, JCB);
  // Charged first, then not charged yet, then paid; by name within.
  assert.deepEqual(
    charges.map((c) => c.id),
    ['netflix', 'manulife', 'vitc', 'grab', 'milk2l'],
  );
  assert.deepEqual(cardTotals(charges), {
    toSettle: 80000, paid: 55000, notCharged: 560000, total: 695000,
  });
});

test('a supplementary link shows only that cardholder\'s charges', async () => {
  const holderItems = [
    ...december,
    item({ id: 'supp', name: 'Supplementary · May Ann', amount_cents: 0, account_id: JCB, is_collection: 1, note: 'Added from RCBC texts for MAY ANN P MINA', status: 'charged' }),
    item({ id: 'snr', name: 'S&R MEMBERSHIP FORT', amount_cents: 935900, parent_id: 'supp', status: 'charged', charged_at: 1796289240 }),
  ];
  const turso = fakeTurso({
    cards: [{ id: JCB, name: 'RCBC Card', holder: 'MAY ANN P MINA' }],
    items: holderItems,
  });
  const res = await handleCard(get(), env, TOKEN, turso.impl, DEC_7);
  const page = await res.text();
  assert.match(page, /<title>May Ann · RCBC Card · December 2026<\/title>/);
  assert.match(page, /Supplementary card charges/);
  assert.ok(page.includes('S&amp;R MEMBERSHIP FORT'));
  for (const other of ['Netflix', 'Manulife', 'Grab', 'milk 2L']) {
    assert.ok(!page.includes(other), `${other} is the main cardholder's`);
  }
  assert.ok(page.includes('₱9,359.00'));
  assert.equal(cardCharges(holderItems, JCB, 'SOMEONE ELSE').length, 0);
});

/** Unix seconds for noon on [day] in Manila (UTC+8). */
const noon = (day) => Date.parse(`${day}T04:00:00Z`) / 1000;

const statement = {
  m11: [
    item({ id: 'early', name: 'Early Nov', amount_cents: 10000, account_id: JCB, status: 'charged', charged_at: noon('2026-11-10') }),
    item({ id: 'mid', name: 'Late Nov', amount_cents: 20000, account_id: JCB, status: 'charged', charged_at: noon('2026-11-20') }),
  ],
  m12: [
    // Charged in the period, bill paid after it: still in the period.
    item({ id: 'elec', name: 'Electric', amount_cents: 300000, account_id: JCB, status: 'paid', charged_at: noon('2026-11-27'), paid_at: noon('2026-12-20') }),
    item({ id: 'after', name: 'After cut-off', amount_cents: 40000, account_id: JCB, status: 'charged', charged_at: noon('2026-12-18') }),
    item({ id: 'due', name: 'Manulife', amount_cents: 540000, account_id: JCB, due_day: 10 }),
    item({ id: 'bpi', name: 'Rent', amount_cents: 2500000, account_id: 'bpi', due_day: 1 }),
  ],
};

test('a date range shows the charges made in a statement period', async () => {
  const turso = fakeTurso({ byMonth: statement });
  const res = await handleCard(
    get(`/card/${TOKEN}?from=2026-11-16&to=2026-12-15`), env, TOKEN, turso.impl, DEC_7);
  assert.equal(res.status, 200);
  const page = await res.text();
  assert.match(page, /<title>JCB · Nov 16, 2026 – Dec 15, 2026<\/title>/);
  for (const name of ['Late Nov', 'Electric', 'Manulife']) assert.ok(page.includes(name), name);
  for (const name of ['Early Nov', 'After cut-off', 'Rent']) assert.ok(!page.includes(name), name);
  assert.ok(page.includes('charged Nov 27 · paid Dec 20'));
  assert.ok(page.includes('value="2026-11-16"') && page.includes('value="2026-12-15"'));
  assert.ok(page.includes('href="?m=2026-12"'), 'back to the month view');
  assert.match(page, /statement period matches the bill/);
  // To settle: Late Nov; paid: Electric; not charged: Manulife.
  assert.ok(page.includes('₱200.00') && page.includes('₱3,000.00') && page.includes('₱5,400.00'));
  // Neighbouring months are read in one query, by bound arguments only.
  const itemsCall = turso.calls[1].body.requests[0].stmt;
  assert.deepEqual(itemsCall.args.map((a) => a.value), ['m11', 'm12', 'm01']);
  assert.ok(!itemsCall.sql.includes('2026'));
});

test('the month view offers the date range, starting on the month', async () => {
  const page = await (await handleCard(get(), env, TOKEN, fakeTurso().impl, DEC_7)).text();
  assert.ok(page.includes('name="from" value="2026-12-01"'));
  assert.ok(page.includes('name="to" value="2026-12-31"'));
});

test('a bad range falls back to the month view', async () => {
  for (const q of ['from=2026-02-30&to=2026-03-01', 'from=2025-01-01&to=2026-12-31',
    'from=x&to=2026-12-01', 'from=2026-12-01']) {
    const page = await (await handleCard(get(`/card/${TOKEN}?${q}`), env, TOKEN, fakeTurso().impl, DEC_7)).text();
    assert.match(page, /<title>JCB · December 2026<\/title>/, q);
  }
});

test('range helpers', () => {
  assert.deepEqual(parseRange('2026-12-15', '2026-11-16'), { from: '2026-11-16', to: '2026-12-15' });
  assert.equal(parseRange('2026-11-31', '2026-12-01'), null);
  // Late at night UTC is the next day in Manila.
  assert.equal(chargeDay({ status: 'charged', charged_at: Date.parse('2026-11-30T17:00:00Z') / 1000 }, '2026-12'), '2026-12-01');
  assert.equal(chargeDay({ status: 'paid', paid_at: noon('2026-12-05') }, '2026-12'), '2026-12-05');
  assert.equal(chargeDay({ status: 'planned', due_day: 31 }, '2026-11'), '2026-11-30');
  assert.equal(chargeDay({ status: 'allotted', due_day: null }, '2026-11'), '2026-11-01');
});

test('charges are listed newest first', async () => {
  const supp = [
    item({ id: 'supp', name: 'Supplementary · May Ann', amount_cents: 0, account_id: JCB, is_collection: 1, note: 'Added from RCBC texts for MAY ANN P MINA', status: 'charged' }),
    item({ id: 'a', name: 'Dec 3 lunch', amount_cents: 100, parent_id: 'supp', status: 'charged', charged_at: noon('2026-12-03') }),
    item({ id: 'b', name: 'Dec 9 grocery', amount_cents: 200, parent_id: 'supp', status: 'charged', charged_at: noon('2026-12-09') }),
    item({ id: 'c', name: 'Dec 5 paid', amount_cents: 300, parent_id: 'supp', status: 'paid', charged_at: noon('2026-12-05'), paid_at: noon('2026-12-20') }),
    item({ id: 'd', name: 'Dec 9 early', amount_cents: 400, parent_id: 'supp', status: 'charged', charged_at: noon('2026-12-09') - 3600 }),
  ];
  const turso = fakeTurso({ cards: [{ id: JCB, name: 'RCBC Card', holder: 'MAY ANN P MINA' }], items: supp });
  const page = await (await handleCard(get(), env, TOKEN, turso.impl, DEC_7)).text();
  const order = ['Dec 9 grocery', 'Dec 9 early', 'Dec 5 paid', 'Dec 3 lunch'].map((n) => page.indexOf(n));
  assert.ok(order.every((i) => i > 0));
  assert.deepEqual([...order].sort((x, y) => x - y), order);

  // In a range too, across months; not-yet-charged ones sit on their due day.
  const ranged = newestFirst([
    { name: 'Nov 20', status: 'charged', charged_at: noon('2026-11-20'), ym: '2026-11' },
    { name: 'Due 10', status: 'planned', due_day: 10, ym: '2026-12' },
    { name: 'Dec 1', status: 'charged', charged_at: noon('2026-12-01'), ym: '2026-12' },
  ], (c) => c.ym);
  assert.deepEqual(ranged.map((c) => c.name), ['Due 10', 'Dec 1', 'Nov 20']);
});

test('with a statement day, the page goes by statement period', async () => {
  const cards = [{ id: JCB, name: 'JCB', statement_day: 15 }];
  const open = async (q = '') => (await handleCard(
    get(`/card/${TOKEN}${q}`), env, TOKEN, fakeTurso({ cards, byMonth: statement }).impl, DEC_7)).text();

  // Dec 7 is in the period that closes Dec 15.
  let page = await open();
  assert.match(page, /<title>JCB · Nov 16, 2026 – Dec 15, 2026<\/title>/);
  for (const name of ['Late Nov', 'Electric', 'Manulife']) assert.ok(page.includes(name), name);
  for (const name of ['Early Nov', 'After cut-off']) assert.ok(!page.includes(name), name);
  assert.ok(page.includes('href="?p=2026-11"'), 'earlier');
  assert.ok(!page.includes('href="?p=2027-01"'), 'no later than the current period');
  assert.match(page, /closes on the 15th/);
  assert.ok(page.includes('href="?m=2026-12"'), 'calendar month');

  // The period before.
  page = await open('?p=2026-11');
  assert.match(page, /<title>JCB · Oct 16, 2026 – Nov 15, 2026<\/title>/);
  assert.ok(page.includes('Early Nov') && !page.includes('Late Nov'));
  assert.ok(page.includes('href="?p=2026-12"'), 'later');

  // A future or malformed period shows the current one.
  for (const q of ['?p=2027-05', '?p=nope']) {
    assert.match(await open(q), /<title>JCB · Nov 16, 2026 – Dec 15, 2026<\/title>/, q);
  }

  // A calendar month and picked dates still work, with a way back.
  page = await open('?m=2026-12');
  assert.match(page, /<title>JCB · December 2026<\/title>/);
  assert.match(page, /Statement view/);
  page = await open('?from=2026-12-01&to=2026-12-31');
  assert.match(page, /<title>JCB · Dec 1, 2026 – Dec 31, 2026<\/title>/);
  assert.match(page, /Statement view/);
});

test('statement period helpers', () => {
  assert.deepEqual(statementPeriod('2026-12', 15), { from: '2026-11-16', to: '2026-12-15' });
  assert.deepEqual(statementPeriod('2027-01', 15), { from: '2026-12-16', to: '2027-01-15' });
  // Past a short month's end: its last day.
  assert.deepEqual(statementPeriod('2026-03', 30), { from: '2026-03-01', to: '2026-03-30' });
  assert.deepEqual(statementPeriod('2026-02', 30), { from: '2026-01-31', to: '2026-02-28' });
  // The 31st: calendar months.
  assert.deepEqual(statementPeriod('2026-12', 31), { from: '2026-12-01', to: '2026-12-31' });
  assert.equal(currentPeriodEnd('2026-12-15', 15), '2026-12');
  assert.equal(currentPeriodEnd('2026-12-16', 15), '2027-01');
  assert.equal(currentPeriodEnd('2026-12-31', 31), '2026-12');
});
