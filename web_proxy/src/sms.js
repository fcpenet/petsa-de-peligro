// Adds supplementary card charges from bank text messages, at POST /api/sms.
//
// An iPhone Shortcut forwards each text from "RCBC Credit", e.g.
//
//   Your supplementary, MAY ANN P MINA with Card ending in xxxx1104 has spent
//   PHP9359.00 at S&R MEMBERSHIP FORT on 12/03 5:14PM. If you have concerns…
//
// and this adds a Charged expense named after the store (S&R MEMBERSHIP
// FORT, ₱9,359.00, charged Dec 3 5:14 PM) to that month's collection for the
// cardholder ("Supplementary · May Ann"), creating the month and the
// collection when missing. The same text twice adds it once.
//
// Cloudflare Access must let /api/sms through (a Bypass application); the
// request is checked against SMS_TOKEN instead.
//
// Required environment:
//   TURSO_URL, TURSO_TOKEN  same as the proxy
//   SMS_TOKEN               secret the Shortcut sends as "Authorization:
//                           Bearer <SMS_TOKEN>"
//   SMS_CARDS               last four digits → account name, e.g.
//                           "1104=RCBC Card" (comma-separated for more)

import { query } from './turso.js';

const TIME_ZONE_OFFSET_HOURS = 8; // Asia/Manila, no daylight saving

const SUPPLEMENTARY_RE =
  /supplementary,\s*(.+?)\s+with card ending in\s*x*(\d{4})\s+has spent\s+PHP\s*([\d,]+(?:\.\d{1,2})?)\s+at\s+(.+?)\s+on\s+(\d{1,2})\/(\d{1,2})\s+(\d{1,2}):(\d{2})\s*([AP]M)/i;

const json = (status, body) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });

/** Compares two strings without leaking where they differ. */
function sameSecret(a, b) {
  const x = new TextEncoder().encode(`${a}`);
  const y = new TextEncoder().encode(`${b}`);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  }
  return diff === 0;
}

/** 'MAY ANN P MINA' → 'May Ann' (initials and surname dropped). */
export function shortName(holder) {
  const words = holder.trim().split(/\s+/).filter((w) => w.length > 1);
  const kept = words.length > 2 ? words.slice(0, -1) : words;
  return kept
    .map((w) => w[0].toUpperCase() + w.slice(1).toLowerCase())
    .join(' ');
}

/**
 * Reads a supplementary charge text, or returns null. [received] (when the
 * text arrived) gives the year, which the text leaves out: a charge dated
 * after the month it arrived in is from the year before.
 */
export function parseSupplementary(text, received) {
  const m = SUPPLEMENTARY_RE.exec(`${text}`.replace(/\s+/g, ' '));
  if (!m) return null;
  const [, holder, last4, amount, store, mm, dd, hh, min, ampm] = m;
  const month = Number(mm);
  const day = Number(dd);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  const local = new Date(received.getTime() + TIME_ZONE_OFFSET_HOURS * 3600e3);
  let year = local.getUTCFullYear();
  if (month > local.getUTCMonth() + 2) year -= 1;
  let hour = Number(hh) % 12;
  if (ampm.toUpperCase() === 'PM') hour += 12;
  const chargedAt =
    Date.UTC(year, month - 1, day, hour - TIME_ZONE_OFFSET_HOURS, Number(min)) /
    1000;
  return {
    holder: holder.trim().replace(/\s+/g, ' ').toUpperCase(),
    last4,
    amountCents: Math.round(Number(amount.replace(/,/g, '')) * 100),
    store: store.trim().replace(/\s+/g, ' '),
    yearMonth: `${year}-${String(month).padStart(2, '0')}`,
    chargedAt,
  };
}

/** "1104=RCBC Card, 2222=JCB" → { '1104': 'RCBC Card', … } */
export function parseCards(setting) {
  return Object.fromEntries(
    `${setting || ''}`
      .split(',')
      .map((pair) => pair.split('=').map((s) => s.trim()))
      .filter(([k, v]) => /^\d{4}$/.test(k) && v),
  );
}

/** What marks the cardholder's collection, so it's found even if renamed. */
const collectionNote = (holder) => `Added from RCBC texts for ${holder}`;

/**
 * Adds [charge] (from [parseSupplementary]) to the account named
 * [accountName]. Returns { added, … }. Each statement is safe to repeat:
 * the month, the collection and the charge are only added when missing.
 */
export async function addSupplementaryCharge(env, charge, accountName, {
  fetchImpl = fetch,
  newId = () => crypto.randomUUID(),
  now = new Date(),
} = {}) {
  const [accounts] = await query(env, fetchImpl, [[
    `SELECT id FROM accounts
     WHERE name = ? AND type = 'creditCard' AND deleted_at IS NULL
     ORDER BY archived LIMIT 1`,
    [accountName],
  ]]);
  if (accounts.length === 0) {
    return { added: false, reason: `no credit card named ${accountName}` };
  }
  const card = accounts[0].id;
  const stamp = Math.floor(now.getTime() / 1000);
  const note = collectionNote(charge.holder);
  const itemId = newId();
  // The cardholder's collection in the charge's month.
  const collectionSql = `SELECT c.id FROM items c JOIN months m ON m.id = c.month_id
     WHERE m.year_month = ? AND m.deleted_at IS NULL AND c.deleted_at IS NULL
       AND c.is_collection = 1 AND c.parent_id IS NULL AND c.note = ?
     ORDER BY c.sort_order LIMIT 1`;

  const [, , , , [result]] = await query(env, fetchImpl, [
    [
      'INSERT OR IGNORE INTO months (id, updated_at, year_month) VALUES (?, ?, ?)',
      [newId(), stamp, charge.yearMonth],
    ],
    [
      `INSERT INTO items (id, updated_at, month_id, parent_id, account_id, name,
         amount_cents, kind, status, sort_order, is_collection, note)
       SELECT ?, ?, m.id, NULL, ?, ?, 0, 'expense', 'planned',
         COALESCE((SELECT MAX(sort_order) + 1 FROM items WHERE month_id = m.id), 0),
         1, ?
       FROM months m
       WHERE m.year_month = ? AND m.deleted_at IS NULL
         AND NOT EXISTS (
           SELECT 1 FROM items c
           WHERE c.month_id = m.id AND c.deleted_at IS NULL
             AND c.is_collection = 1 AND c.parent_id IS NULL AND c.note = ?)`,
      [newId(), stamp, card, `Supplementary · ${shortName(charge.holder)}`, note,
        charge.yearMonth, note],
    ],
    [
      // Skipped when the month already has this charge on the card: the
      // same amount, charged at the same minute or at the same store.
      `INSERT INTO items (id, updated_at, month_id, parent_id, account_id, name,
         amount_cents, kind, status, charged_at, sort_order, is_collection, note)
       SELECT ?, ?, c.month_id, c.id, NULL, ?, ?, 'expense', 'charged', ?,
         COALESCE((SELECT MAX(sort_order) + 1 FROM items WHERE parent_id = c.id), 0),
         0, ?
       FROM items c WHERE c.id = (${collectionSql})
         AND NOT EXISTS (
           SELECT 1 FROM items d
           LEFT JOIN items p ON p.id = d.parent_id
           LEFT JOIN items g ON g.id = p.parent_id
           WHERE d.month_id = c.month_id AND d.deleted_at IS NULL
             AND d.amount_cents = ?
             AND (d.charged_at = ? OR lower(trim(d.name)) = lower(?))
             AND COALESCE(d.account_id, p.account_id, g.account_id) = ?)`,
      [itemId, stamp, charge.store, charge.amountCents, charge.chargedAt,
        `${shortName(charge.holder)} · supplementary`, charge.yearMonth, note,
        charge.amountCents, charge.chargedAt, charge.store, card],
    ],
    [
      // The collection follows its sub-expenses: its earliest status.
      `UPDATE items SET updated_at = ?, paid_at = NULL, status = (
         SELECT CASE MIN(CASE s.status WHEN 'planned' THEN 0 WHEN 'allotted' THEN 1
                                       WHEN 'charged' THEN 2 ELSE 3 END)
           WHEN 0 THEN 'planned' WHEN 1 THEN 'allotted' ELSE 'charged' END
         FROM items s WHERE s.parent_id = items.id AND s.deleted_at IS NULL)
       WHERE id = (SELECT parent_id FROM items WHERE id = ?)`,
      [stamp, itemId],
    ],
    ['SELECT COUNT(*) AS added FROM items WHERE id = ?', [itemId]],
  ]);
  return result.added === 1
    ? { added: true, id: itemId }
    : { added: false, reason: 'already added' };
}

/** Handles POST /api/sms with { text, received? } or the text as the body. */
export async function handleSms(request, env, fetchImpl = fetch, now = new Date()) {
  if (request.method !== 'POST') return json(405, { error: 'POST only' });
  const missing = ['TURSO_URL', 'TURSO_TOKEN', 'SMS_TOKEN', 'SMS_CARDS']
    .filter((name) => !env[name]);
  if (missing.length) {
    return json(500, { error: `not configured: ${missing.join(', ')}` });
  }
  const auth = request.headers.get('Authorization') || '';
  if (!sameSecret(auth, `Bearer ${env.SMS_TOKEN}`)) {
    return json(401, { error: 'bad token' });
  }

  const raw = await request.text();
  let text = raw;
  let received = now;
  try {
    const body = JSON.parse(raw);
    if (body && typeof body === 'object') {
      text = body.text ?? body.message ?? '';
      const r = body.received ? new Date(body.received) : null;
      if (r && !Number.isNaN(r.getTime())) received = r;
    }
  } catch {
    // Plain text body.
  }

  const message = typeof text === 'string' ? text : JSON.stringify(text);
  const respond = async (status, body, outcome, detail, itemId = null) => {
    await logRequest(env, fetchImpl, { now, message, outcome, detail, itemId });
    return json(status, body);
  };

  const charge = parseSupplementary(message, received);
  if (!charge) {
    const reason = 'not a supplementary charge text';
    return respond(200, { added: false, reason }, 'ignored',
      message.trim() ? reason : 'empty text (run by hand, or the Shortcut sent no message)');
  }
  const account = parseCards(env.SMS_CARDS)[charge.last4];
  const what = `${charge.store} · ₱${(charge.amountCents / 100).toFixed(2)} · ${charge.yearMonth}`;
  if (!account) {
    const reason = `no account for card ending ${charge.last4}`;
    return respond(200, { added: false, reason }, 'unknown_card', `${reason} (${what})`);
  }
  try {
    const result = await addSupplementaryCharge(env, charge, account, { fetchImpl, now });
    return respond(200, {
      ...result,
      store: charge.store,
      amount: charge.amountCents / 100,
      month: charge.yearMonth,
    },
    result.added ? 'added' : result.reason === 'already added' ? 'duplicate' : 'unknown_card',
    result.added ? what : `${result.reason} (${what})`,
    result.added ? result.id : null);
  } catch (e) {
    return respond(502, { error: 'could not save, try again' }, 'error', `${e.message} (${what})`);
  }
}

const LOG_DAYS = 90;
const MAX_MESSAGE = 2000;

/**
 * Keeps a record of an authorised request for the hidden log page (table
 * sms_log), and drops records older than [LOG_DAYS]. Never throws: a log
 * that can't be written mustn't lose the charge.
 */
export async function logRequest(env, fetchImpl, { now, message, outcome, detail, itemId }, newId = () => crypto.randomUUID()) {
  const stamp = Math.floor(now.getTime() / 1000);
  try {
    await query(env, fetchImpl, [
      [
        `INSERT INTO sms_log (id, updated_at, received_at, message, outcome, detail, item_id)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        [newId(), stamp, stamp, `${message}`.slice(0, MAX_MESSAGE), outcome, detail ?? null, itemId],
      ],
      ['DELETE FROM sms_log WHERE received_at < ?', [stamp - LOG_DAYS * 86400]],
    ]);
  } catch {
    // The table may not exist until the app has upgraded the database.
  }
}
