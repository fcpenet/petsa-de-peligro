import { test } from 'node:test';
import assert from 'node:assert/strict';

import { handleSms, parseCards, parseSupplementary, shortName } from '../src/sms.js';

const TEXT =
  'Your supplementary, MAY ANN P MINA with Card ending in xxxx1104 has spent ' +
  'PHP9359.00 at S&R MEMBERSHIP FORT on 12/03 5:14PM. If you have concerns, ' +
  'call 0288881883.';
const env = {
  TURSO_URL: 'libsql://petsa-x.turso.io',
  TURSO_TOKEN: 'secret',
  SMS_TOKEN: 's'.repeat(43),
  SMS_CARDS: '1104=RCBC Card',
};
const DEC_7 = new Date('2026-12-07T04:00:00Z');

test('reads the RCBC supplementary text', () => {
  const c = parseSupplementary(TEXT, DEC_7);
  assert.deepEqual(c, {
    holder: 'MAY ANN P MINA',
    last4: '1104',
    amountCents: 935900,
    store: 'S&R MEMBERSHIP FORT',
    yearMonth: '2026-12',
    // Dec 3 2026 5:14 PM in Manila = 09:14 UTC.
    chargedAt: Date.UTC(2026, 11, 3, 9, 14) / 1000,
  });
});

test('amounts with commas and cents, extra spaces, AM, midnight', () => {
  const c = parseSupplementary(
    'Your supplementary, MAY ANN P MINA with Card ending in xxxx1104 has spent ' +
    'PHP12,953.57 at ACE HARDWARE  MARKET M on 11/27 12:05AM.',
    DEC_7,
  );
  assert.equal(c.amountCents, 1295357);
  assert.equal(c.store, 'ACE HARDWARE MARKET M');
  assert.equal(c.yearMonth, '2026-11');
  assert.equal(c.chargedAt, Date.UTC(2026, 10, 26, 16, 5) / 1000);
});

test('a December charge texted in January is last year\'s', () => {
  const c = parseSupplementary(TEXT.replace('12/03', '12/31'), new Date('2027-01-01T02:00:00Z'));
  assert.equal(c.yearMonth, '2026-12');
  const jan = parseSupplementary(TEXT.replace('12/03', '01/01'), new Date('2027-01-01T02:00:00Z'));
  assert.equal(jan.yearMonth, '2027-01');
});

test('other texts are ignored', () => {
  assert.equal(parseSupplementary('Your OTP is 123456', DEC_7), null);
  assert.equal(parseSupplementary(TEXT.replace('13', '13'), DEC_7)?.last4, '1104');
  assert.equal(parseSupplementary(TEXT.replace('12/03', '13/03'), DEC_7), null);
});

test('names and card settings', () => {
  assert.equal(shortName('MAY ANN P MINA'), 'May Ann');
  assert.equal(shortName('JOSE RIZAL'), 'Jose Rizal');
  assert.deepEqual(parseCards('1104=RCBC Card, 2222 = JCB, bad=x'), {
    1104: 'RCBC Card',
    2222: 'JCB',
  });
});

/** Fake Turso: records statements; answers the card lookup and the count. */
function fakeTurso({ added = 1, card = true } = {}) {
  const calls = [];
  const impl = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push(body);
    const results = body.requests.filter((r) => r.type === 'execute').map(({ stmt }) => {
      const rows = stmt.sql.includes('FROM accounts')
        ? (card ? [[{ type: 'text', value: 'rcbc' }]] : [])
        : stmt.sql.includes('COUNT(*) AS added')
          ? [[{ type: 'integer', value: `${added}` }]]
          : [];
      const cols = stmt.sql.includes('FROM accounts')
        ? [{ name: 'id' }]
        : stmt.sql.includes('COUNT(*)') ? [{ name: 'added' }] : [];
      return { type: 'ok', response: { type: 'execute', result: { cols, rows } } };
    });
    return new Response(JSON.stringify({ baton: null, results }), { status: 200 });
  };
  return { impl, calls };
}

const post = (body, token = env.SMS_TOKEN) =>
  new Request('https://petsa.pages.dev/api/sms', {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });

test('adds the charge to the cardholder\'s collection', async () => {
  const turso = fakeTurso();
  const res = await handleSms(post({ text: TEXT }), env, turso.impl, DEC_7);
  assert.equal(res.status, 200);
  assert.deepEqual(
    { ...(await res.json()), id: undefined },
    { added: true, id: undefined, store: 'S&R MEMBERSHIP FORT', amount: 9359, month: '2026-12' },
  );
  const [lookup, write] = turso.calls;
  assert.equal(lookup.requests[0].stmt.args[0].value, 'RCBC Card');
  const sql = write.requests.filter((r) => r.type === 'execute');
  assert.match(sql[0].stmt.sql, /INSERT OR IGNORE INTO months/);
  assert.match(sql[1].stmt.sql, /is_collection/);
  assert.equal(sql[1].stmt.args[3].value, 'Supplementary · May Ann');
  const charge = sql[2].stmt.args;
  assert.equal(charge[2].value, 'S&R MEMBERSHIP FORT');
  assert.deepEqual(charge[3], { type: 'integer', value: '935900' });
  assert.match(sql[2].stmt.sql, /'charged'/);
  // Nothing user-supplied is ever spliced into the SQL.
  for (const r of sql) assert.ok(!r.stmt.sql.includes('S&R'));
});

test('the same text twice is added once', async () => {
  const res = await handleSms(post({ text: TEXT }), env, fakeTurso({ added: 0 }).impl, DEC_7);
  assert.equal((await res.json()).reason, 'already added');
});

test('a plain-text body works too', async () => {
  const res = await handleSms(post(TEXT), env, fakeTurso().impl, DEC_7);
  assert.equal((await res.json()).added, true);
});

test('needs the token', async () => {
  for (const token of ['', 'wrong', `${env.SMS_TOKEN}x`]) {
    const res = await handleSms(post({ text: TEXT }, token), env, async () => {
      throw new Error('should not reach Turso');
    });
    assert.equal(res.status, 401, token);
  }
  assert.equal((await handleSms(new Request('https://x/api/sms'), env)).status, 405);
});

test('fails closed when not configured', async () => {
  const res = await handleSms(post({ text: TEXT }), { ...env, SMS_TOKEN: '' });
  assert.equal(res.status, 500);
});

test('other texts and unknown cards are skipped', async () => {
  let res = await handleSms(post({ text: 'Your OTP is 1' }), env, fakeTurso().impl, DEC_7);
  assert.equal((await res.json()).added, false);
  res = await handleSms(post({ text: TEXT.replace('1104', '9999') }), env, fakeTurso().impl, DEC_7);
  assert.match((await res.json()).reason, /9999/);
  res = await handleSms(post({ text: TEXT }), env, fakeTurso({ card: false }).impl, DEC_7);
  assert.match((await res.json()).reason, /no credit card named RCBC Card/);
});

test('uses when the text arrived for the year', async () => {
  const turso = fakeTurso();
  const res = await handleSms(
    post({ text: TEXT.replace('12/03', '12/31'), received: '2027-01-01T10:00:00+08:00' }),
    env, turso.impl, new Date('2027-01-03T00:00:00Z'));
  assert.equal((await res.json()).month, '2026-12');
});

/** The sms_log rows a fake Turso was asked to write. */
const logged = (turso) =>
  turso.calls
    .flatMap((c) => c.requests)
    .filter((r) => r.type === 'execute' && r.stmt.sql.includes('INSERT INTO sms_log'))
    .map((r) => r.stmt.args.map((a) => a.value ?? null));

test('each authorised request is logged with what happened', async () => {
  let turso = fakeTurso();
  await handleSms(post({ text: TEXT }), env, turso.impl, DEC_7);
  let [row] = logged(turso);
  // id, updated_at, received_at, message, outcome, detail, item_id
  assert.equal(row[3], TEXT);
  assert.equal(row[4], 'added');
  assert.equal(row[5], 'S&R MEMBERSHIP FORT · ₱9359.00 · 2026-12');
  assert.ok(row[6]);

  turso = fakeTurso({ added: 0 });
  await handleSms(post({ text: TEXT }), env, turso.impl, DEC_7);
  [row] = logged(turso);
  assert.equal(row[4], 'duplicate');
  assert.equal(row[6], null);

  turso = fakeTurso();
  await handleSms(post({ text: '' }), env, turso.impl, DEC_7);
  [row] = logged(turso);
  assert.equal(row[4], 'ignored');
  assert.match(row[5], /empty text/);

  turso = fakeTurso();
  await handleSms(post({ text: 'Hello' }), env, turso.impl, DEC_7);
  assert.equal(logged(turso)[0][3], 'Hello');
});

test('requests without the key are never logged', async () => {
  const turso = fakeTurso();
  await handleSms(post({ text: TEXT }, 'wrong'), env, turso.impl, DEC_7);
  assert.equal(turso.calls.length, 0);
});

test('a log that cannot be written does not lose the charge', async () => {
  const base = fakeTurso();
  const impl = async (url, init) => {
    if (init.body.includes('INSERT INTO sms_log')) {
      return new Response('no such table', { status: 400 });
    }
    return base.impl(url, init);
  };
  const res = await handleSms(post({ text: TEXT }), env, impl, DEC_7);
  assert.equal((await res.json()).added, true);
});
