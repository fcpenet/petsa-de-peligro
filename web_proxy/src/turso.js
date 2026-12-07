// Runs fixed statements against Turso from a Pages Function.

import { pipelineUrl } from './proxy.js';

const arg = (v) =>
  v === null || v === undefined
    ? { type: 'null' }
    : typeof v === 'number'
      ? Number.isInteger(v)
        ? { type: 'integer', value: `${v}` }
        : { type: 'float', value: v }
      : { type: 'text', value: `${v}` };

const value = (cell) =>
  cell.type === 'null'
    ? null
    : cell.type === 'integer'
      ? Number(cell.value)
      : cell.value;

/**
 * Runs [statements] ([sql, args]) in one Turso pipeline and returns each
 * one's rows as objects. Throws when Turso or any statement fails.
 */
export async function query(env, fetchImpl, statements) {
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
      Object.fromEntries(cols.map((c, j) => [c.name, value(row[j])])));
  });
}
