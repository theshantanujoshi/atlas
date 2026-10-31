// Read-only raw-data cross-check; prints JSON without changing the bundle.
// Usage: node cross-check.mjs <bundle-directory>
import fs from 'node:fs';
import crypto from 'node:crypto';
import path from 'node:path';

if (process.argv.length !== 3) throw new Error('Usage: node cross-check.mjs <bundle-directory>');
const root = path.resolve(process.argv[2]);
const bytes = fs.readFileSync(path.join(root, 'benchmark-samples.csv'));
// This benchmark emits unquoted numeric fields and fixed workload names.
const lines = bytes.toString('utf8').replace(/^\uFEFF/, '').trim().split(/\r?\n/);
const columns = lines.shift().split(',');
const rows = lines.map(line => {
  const values = line.split(',');
  if (values.length !== columns.length) throw new Error('Incomplete CSV row');
  return Object.fromEntries(values.map((value, index) => [columns[index], value]));
});
const summary = JSON.parse(fs.readFileSync(path.join(root, 'benchmark-summary.json'), 'utf8').replace(/^\uFEFF/, ''));

function stat(values, kind) {
  const sorted = values.map(Number).sort((a, b) => a - b);
  if (!sorted.length || sorted.some(v => !Number.isFinite(v))) throw new Error('Invalid measurements');
  if (kind === 'max') return sorted.at(-1);
  if (kind === 'p95') return sorted[Math.ceil(sorted.length * 0.95) - 1];
  return (sorted[Math.floor((sorted.length - 1) / 2)] + sorted[Math.floor(sorted.length / 2)]) / 2;
}
const select = (workload, count) => rows.filter(r => r.workload === workload && Number(r.vm_count) === count);
const checks = [];
function gate(name, values, kind, limit, reported = null) {
  const actual = stat(values, kind);
  const hasSummary = arguments.length === 5;
  if (hasSummary && (!Number.isFinite(reported) ||
      Math.abs(actual - reported) > 1e-9 * Math.max(1, Math.abs(actual)))) {
    throw new Error(`${name}: summary mismatch`);
  }
  checks.push({name, statistic: kind, actual, limit, passed: actual <= limit,
    summary_matches: hasSummary ? true : null});
}
for (const count of [1, 8]) {
  const values = select('cpu', count).map(r => Number(r.guest_useful_ms) / Number(r.native_ms));
  for (const kind of ['median', 'p95']) {
    gate(`${count}-VM CPU guest/native ratio ${kind}`, values, kind,
      kind === 'median' ? 2.5 : count === 1 ? 3 : 3.5,
      summary.groups[`cpu_${count}`].metrics.guest_to_native_useful_ratio[kind]);
  }
}
for (const [name, workload, count, field, limit, batch] of [
  ['eight-VM CPU group wall p95 ms', 'cpu', 8, 'batch_wall_ms', 250, true],
  ['eight-VM full lifecycle p95 ms', 'startup', 8, 'batch_wall_ms', 500, true],
  ['eight-VM worker process start p95 ms', 'startup', 8, 'worker_process_start_ms', 60, false],
  ['console execution p95 ms', 'console', 1, 'guest_execution_ms', 40, false]
]) {
  let data = select(workload, count);
  if (batch) data = data.filter(r => r.worker_index === '0');
  gate(name, data.map(r => r[field]), 'p95', limit, summary.groups[`${workload}_${count}`].metrics[field].p95);
}
const aggregates = new Map();
for (const row of select('startup', 8)) {
  aggregates.set(row.sample_index, (aggregates.get(row.sample_index) || 0) + Number(row.worker_private_bytes));
}
gate('eight ready workers maximum private bytes', [...aggregates.values()], 'max', 24 * 1024 * 1024);
const cpu8 = select('cpu', 8);
const diagnostic = {
  eight_vm_batch_ms: Object.fromEntries(['median', 'p95'].map(kind =>
    [kind, stat(cpu8.filter(r => r.worker_index === '0').map(r => r.batch_wall_ms), kind)])),
  eight_vm_guest_execution_ms: Object.fromEntries(['median', 'p95'].map(kind =>
    [kind, stat(cpu8.map(r => r.guest_execution_ms), kind)])),
  native_ms: {one_vm_median: stat(select('cpu', 1).map(r => r.native_ms), 'median'),
    eight_vm_median: stat(cpu8.map(r => r.native_ms), 'median')},
  eight_vm_batches_over_250ms: cpu8.filter(r => r.worker_index === '0' && Number(r.batch_wall_ms) > 250).length,
  cpu_overlap_rows: rows.filter(r => r.workload === 'cpu' && r.overlap_confirmed === '1').length,
  eight_vm_reported_guest_commit_bytes: 8 * 1048576
};
const result = {csv_sha256: crypto.createHash('sha256').update(bytes).digest('hex'),
  row_count: rows.length, checks, all_passed: checks.every(c => c.passed), diagnostic};
if (result.csv_sha256 !== summary.csv_sha256 || rows.length !== 930) throw new Error('Dataset identity/count mismatch');
// Exit 0 means cross-check succeeded; all_passed records performance acceptance.
process.stdout.write(JSON.stringify(result, null, 2) + '\n');
