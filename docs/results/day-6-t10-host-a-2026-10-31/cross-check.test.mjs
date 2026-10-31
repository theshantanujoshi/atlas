// Run from the repository root: node --test <this-file>
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
import test from 'node:test';

const bundle = path.dirname(fileURLToPath(import.meta.url));
const script = path.join(bundle, 'cross-check.mjs');
const run = (...args) => spawnSync(process.execPath, [script, ...args], {encoding: 'utf8'});

test('reports the two observed performance failures without failing the calculation', () => {
  const result = run(bundle);
  assert.equal(result.status, 0, result.stderr);
  const data = JSON.parse(result.stdout);
  assert.equal(data.all_passed, false);
  assert.deepEqual(data.checks.filter(c => !c.passed).map(c => c.name),
    ['eight-VM CPU group wall p95 ms', 'eight-VM full lifecycle p95 ms']);
});
test('accepts the historical passing prototype data', () => {
  const result = run(path.resolve(bundle, '..'));
  assert.equal(result.status, 0, result.stderr);
  assert.equal(JSON.parse(result.stdout).all_passed, true);
});
test('rejects a missing target directory', () => {
  const result = run();
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Usage:/);
});
for (const mutation of ['missing', 'forged']) {
  test(`rejects a ${mutation} summary statistic`, () => {
    const build = path.resolve(bundle, '../../../build');
    fs.mkdirSync(build, {recursive: true});
    const fixture = fs.mkdtempSync(path.join(build, 't10-cross-check-'));
    fs.copyFileSync(path.join(bundle, 'benchmark-samples.csv'), path.join(fixture, 'benchmark-samples.csv'));
    const summary = JSON.parse(fs.readFileSync(path.join(bundle, 'benchmark-summary.json'), 'utf8').replace(/^\uFEFF/, ''));
    const ratio = summary.groups.cpu_1.metrics.guest_to_native_useful_ratio;
    if (mutation === 'missing') delete ratio.median;
    else ratio.median = 0;
    fs.writeFileSync(path.join(fixture, 'benchmark-summary.json'), JSON.stringify(summary));
    const result = run(fixture);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /summary mismatch/);
  });
}
