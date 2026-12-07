// No-login card page, served at /card/<token>.
//
// A supplementary cardholder opens a link the owner created in the app
// (table card_shares). The page is read-only and shows one credit card's
// charges for a month. It runs only the fixed SELECTs below, always scoped
// to the card the token belongs to; the Turso token never leaves Cloudflare.
//
// Cloudflare Access must let /card/* through without a login (a Bypass
// application for that path); everything else stays behind Access.
//
// Required environment: TURSO_URL, TURSO_TOKEN (same as the proxy).

import { pipelineUrl } from './proxy.js';

const TOKEN_RE = /^[A-Za-z0-9_-]{43}$/;
const MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/;
const TIME_ZONE = 'Asia/Manila';

const SECURITY_HEADERS = {
  'Cache-Control': 'no-store',
  'Referrer-Policy': 'no-referrer',
  'X-Robots-Tag': 'noindex, nofollow',
  'X-Frame-Options': 'DENY',
  'X-Content-Type-Options': 'nosniff',
  'Content-Security-Policy':
    "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; " +
    "base-uri 'none'; frame-ancestors 'none'",
};

const html = (status, body) =>
  new Response(body, {
    status,
    headers: { 'Content-Type': 'text/html; charset=utf-8', ...SECURITY_HEADERS },
  });

/** Escapes text for HTML element content and attribute values. */
export const escapeHtml = (s) =>
  `${s}`.replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  })[c]);

/** ₱1,234.50 */
export const formatPeso = (cents) =>
  `${cents < 0 ? '-' : ''}₱${(Math.abs(cents) / 100).toLocaleString('en-US', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  })}`;

/** 'YYYY-MM' of [date] in Manila. */
export const manilaMonth = (date) => {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: TIME_ZONE, year: 'numeric', month: '2-digit',
  }).formatToParts(date);
  const get = (t) => parts.find((p) => p.type === t).value;
  return `${get('year')}-${get('month')}`;
};

/** 'December 2026' */
export const monthLabel = (ym) => {
  const [y, m] = ym.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, 1)).toLocaleString('en-US', {
    month: 'long', year: 'numeric', timeZone: 'UTC',
  });
};

/** 'Dec 9' for unix [seconds], in Manila. */
const shortDate = (seconds) =>
  new Date(seconds * 1000).toLocaleString('en-US', {
    month: 'short', day: 'numeric', timeZone: TIME_ZONE,
  });

/** Runs [statements] ([sql, args]) in one Turso pipeline; returns rows. */
async function query(env, fetchImpl, statements) {
  const arg = (v) =>
    v === null ? { type: 'null' } : { type: 'text', value: `${v}` };
  const res = await fetchImpl(pipelineUrl(env.TURSO_URL), {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${env.TURSO_TOKEN}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      requests: [
        ...statements.map(([sql, args = []]) => ({
          type: 'execute',
          stmt: { sql, args: args.map(arg) },
        })),
        { type: 'close' },
      ],
    }),
  });
  if (!res.ok) throw new Error(`Turso HTTP ${res.status}`);
  const body = await res.json();
  return statements.map((_, i) => {
    const r = body.results[i];
    if (r.type !== 'ok') throw new Error(r.error?.message ?? 'query failed');
    const { cols, rows } = r.response.result;
    return rows.map((row) =>
      Object.fromEntries(
        cols.map((c, j) => [
          c.name,
          row[j].type === 'null'
            ? null
            : row[j].type === 'integer'
              ? Number(row[j].value)
              : row[j].value,
        ]),
      ),
    );
  });
}

/**
 * The card's expenses among a month's [items]: those with nothing under
 * them (not collections or budget lines), charged to [cardId] — their own
 * account, else their line's or collection's, or, once paid, the account
 * they were actually paid from.
 */
export function cardCharges(items, cardId) {
  const byId = new Map(items.map((i) => [i.id, i]));
  const hasChildren = new Set(
    items.filter((i) => i.parent_id && byId.has(i.parent_id)).map((i) => i.parent_id),
  );
  const accountOf = (item) => {
    let i = item;
    for (let hops = 0; hops < 3 && i; hops++) {
      if (i.account_id) return i.account_id;
      i = i.parent_id ? byId.get(i.parent_id) : null;
    }
    return null;
  };
  const order = { charged: 0, planned: 1, allotted: 1, paid: 2 };
  return items
    .filter((i) => !i.is_collection && !hasChildren.has(i.id))
    .filter((i) =>
      ((i.status === 'paid' && i.paid_from_account_id) || accountOf(i)) === cardId)
    .sort((a, b) =>
      (order[a.status] ?? 1) - (order[b.status] ?? 1) ||
      a.name.localeCompare(b.name));
}

/** Totals of [charges]: to settle (charged), paid, not charged yet. */
export function cardTotals(charges) {
  const sum = (pred) =>
    charges.filter(pred).reduce((s, i) => s + i.amount_cents, 0);
  return {
    toSettle: sum((i) => i.status === 'charged'),
    paid: sum((i) => i.status === 'paid'),
    notCharged: sum((i) => i.status === 'planned' || i.status === 'allotted'),
    total: sum(() => true),
  };
}

const STATUS_LABELS = {
  planned: 'Not charged yet',
  allotted: 'Not charged yet',
  charged: 'Charged',
  paid: 'Bill paid',
};

const STYLE = `
:root{--bg:#f6f7f9;--card:#fff;--ink:#1b1d21;--muted:#5d6470;--line:#e3e6ea;
--charged:#8a4b00;--charged-bg:#fff1df;--paid:#1e6b3a;--paid-bg:#e5f4ea;
--planned:#4a5361;--planned-bg:#eceff3;--accent:#188038}
@media (prefers-color-scheme:dark){:root{--bg:#121417;--card:#1c1f24;--ink:#e8eaed;
--muted:#a0a7b2;--line:#2c3138;--charged:#ffc27a;--charged-bg:#3a2a14;--paid:#8fd9a8;
--paid-bg:#173222;--planned:#c0c7d1;--planned-bg:#2a2f36;--accent:#6fcf8f}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);
font:16px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:640px;margin:0 auto;padding:20px 16px 40px}
header{display:flex;align-items:center;gap:10px;margin-bottom:4px}
h1{font-size:1.35rem;margin:0}
.sub{color:var(--muted);margin:0 0 16px;font-size:.92rem}
nav{display:flex;align-items:center;gap:8px;margin-bottom:16px;flex-wrap:wrap}
nav a{color:var(--accent);text-decoration:none;padding:6px 10px;border:1px solid var(--line);
border-radius:999px;background:var(--card)}
nav .now{font-weight:600;flex:1;text-align:center;min-width:140px}
nav .off{visibility:hidden}
form{display:flex;gap:8px;margin:-6px 0 16px}
select,button{font:inherit;padding:6px 10px;border-radius:8px;border:1px solid var(--line);
background:var(--card);color:var(--ink)}
.totals{display:grid;grid-template-columns:repeat(3,1fr);gap:8px;margin-bottom:16px}
.tile{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:10px 12px}
.tile .k{color:var(--muted);font-size:.8rem}
.tile .v{font-weight:650;font-variant-numeric:tabular-nums;font-size:1.05rem;
overflow-wrap:anywhere}
ul{list-style:none;margin:0;padding:0;background:var(--card);border:1px solid var(--line);
border-radius:12px;overflow:hidden}
li{display:flex;align-items:center;gap:12px;padding:12px 14px;border-top:1px solid var(--line)}
li:first-child{border-top:0}
.name{flex:1;min-width:0}
.name b{font-weight:550;display:block;overflow-wrap:anywhere}
.name small{color:var(--muted)}
.amt{font-variant-numeric:tabular-nums;font-weight:600;white-space:nowrap}
.chip{display:inline-block;font-size:.75rem;padding:1px 8px;border-radius:999px;margin-right:6px}
.charged{color:var(--charged);background:var(--charged-bg)}
.paid{color:var(--paid);background:var(--paid-bg)}
.planned,.allotted{color:var(--planned);background:var(--planned-bg)}
.empty{padding:24px;text-align:center;color:var(--muted)}
footer{margin-top:18px;color:var(--muted);font-size:.8rem;text-align:center}
@media (max-width:420px){.totals{grid-template-columns:1fr 1fr}.totals .tile:last-child{grid-column:span 2}}
`;

const page = (title, body) => `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>${escapeHtml(title)}</title><style>${STYLE}</style></head>
<body><main>${body}</main></body></html>`;

const notFound = () =>
  html(404, page('Link not working', `
<h1>This link doesn’t work</h1>
<p class="sub">It may have been turned off or replaced. Ask the card owner
for a new one.</p>`));

/** Renders the card page. */
export function renderCard({ cardName, month, months, charges }) {
  const t = cardTotals(charges);
  const i = months.indexOf(month);
  const prev = i > 0 ? months[i - 1] : null;
  const next = i >= 0 && i < months.length - 1 ? months[i + 1] : null;
  const link = (ym, label, cls) => ym
    ? `<a class="${cls}" href="?m=${ym}" rel="nofollow">${label}</a>`
    : `<a class="${cls} off" aria-hidden="true">${label}</a>`;
  const rows = charges.map((c) => {
    const when = c.status === 'paid' && c.paid_at
      ? `paid ${shortDate(c.paid_at)}`
      : c.status === 'charged' && c.charged_at
        ? `charged ${shortDate(c.charged_at)}`
        : c.due_day ? `due on the ${c.due_day}${ordinal(c.due_day)}` : '';
    return `<li><div class="name"><b>${escapeHtml(c.name)}</b>
<small><span class="chip ${c.status}">${STATUS_LABELS[c.status] ?? c.status}</span>${escapeHtml(when)}</small></div>
<div class="amt">${formatPeso(c.amount_cents)}</div></li>`;
  }).join('\n');
  const options = [...months].reverse().map((ym) =>
    `<option value="${ym}"${ym === month ? ' selected' : ''}>${monthLabel(ym)}</option>`,
  ).join('');
  return page(`${cardName} · ${monthLabel(month)}`, `
<header><h1>${escapeHtml(cardName)}</h1></header>
<p class="sub">Charges on this card · read-only</p>
<nav>${link(prev, '‹ Earlier', 'prev')}<span class="now">${monthLabel(month)}</span>${link(next, 'Later ›', 'next')}</nav>
${months.length > 2 ? `<form method="get"><select name="m" aria-label="Month">${options}</select><button>Show</button></form>` : ''}
<section class="totals">
<div class="tile"><div class="k">To settle</div><div class="v">${formatPeso(t.toSettle)}</div></div>
<div class="tile"><div class="k">Bill paid</div><div class="v">${formatPeso(t.paid)}</div></div>
<div class="tile"><div class="k">Not charged yet</div><div class="v">${formatPeso(t.notCharged)}</div></div>
</section>
${charges.length
    ? `<ul>${rows}</ul>`
    : '<ul><li class="empty">Nothing on this card this month.</li></ul>'}
<footer>${charges.length} item${charges.length === 1 ? '' : 's'} · ${formatPeso(t.total)} in all</footer>`);
}

const ordinal = (n) =>
  n % 100 >= 11 && n % 100 <= 13 ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' })[n % 10] ?? 'th';

/** Handles GET /card/<token>[?m=YYYY-MM]. */
export async function handleCard(request, env, token, fetchImpl = fetch, now = new Date()) {
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    return html(405, page('Not allowed', '<h1>Not allowed</h1>'));
  }
  if (!env.TURSO_URL || !env.TURSO_TOKEN) {
    return html(500, page('Not set up', '<h1>This page isn’t set up yet</h1>'));
  }
  if (!TOKEN_RE.test(token || '')) return notFound();

  try {
    const [cards, monthRows] = await query(env, fetchImpl, [
      [
        `SELECT a.id, a.name FROM card_shares s
         JOIN accounts a ON a.id = s.account_id
         WHERE s.token = ? AND s.deleted_at IS NULL
           AND a.deleted_at IS NULL AND a.type = 'creditCard'`,
        [token],
      ],
      ['SELECT id, year_month FROM months WHERE deleted_at IS NULL ORDER BY year_month'],
    ]);
    if (cards.length !== 1) return notFound();
    const card = cards[0];

    const months = monthRows.map((m) => m.year_month);
    const wanted = new URL(request.url).searchParams.get('m');
    const current = manilaMonth(now);
    const month =
      (MONTH_RE.test(wanted || '') && months.includes(wanted) && wanted) ||
      (months.includes(current) && current) ||
      [...months].reverse().find((m) => m <= current) ||
      months[months.length - 1] ||
      current;
    const monthId = monthRows.find((m) => m.year_month === month)?.id;

    const [items] = monthId
      ? await query(env, fetchImpl, [
        [
          `SELECT id, parent_id, name, amount_cents, status, account_id,
                  paid_from_account_id, is_collection, paid_at, charged_at, due_day
           FROM items WHERE month_id = ? AND deleted_at IS NULL`,
          [monthId],
        ],
      ])
      : [[]];

    return html(200, renderCard({
      cardName: card.name,
      month,
      months: months.length ? months : [month],
      charges: cardCharges(items, card.id),
    }));
  } catch {
    return html(502, page('Try again', `
<h1>Couldn’t load this card</h1>
<p class="sub">Please try again in a moment.</p>`));
  }
}
