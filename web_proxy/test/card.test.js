import { test } from 'node:test';
import assert from 'node:assert/strict';

import {
  cardCharges,
  cardTotals,
  escapeHtml,
  formatPeso,
  handleCard,
  manilaMonth,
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
function fakeTurso({ cards = [{ id: JCB, name: 'JCB' }], months, items = december } = {}) {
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
