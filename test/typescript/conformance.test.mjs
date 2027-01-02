// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative, sep } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import * as api from '../../dist/verifier/index.js';
import { encode } from '../../dist/verifier/canonical.js';
import { tagged } from '../../dist/verifier/plain.js';
import { execute } from '../../dist/verifier/runner.js';

const corpusPath = fileURLToPath(new URL('../../priv/conformance', import.meta.url));

function corpusFiles() {
  return new Map(readdirSync(corpusPath, { withFileTypes: true, recursive: true })
    .filter(entry => entry.isFile())
    .map(entry => {
      const path = join(entry.parentPath, entry.name);
      return [relative(corpusPath, path).split(sep).join('/'), readFileSync(path)];
    }));
}

function runCase(surface, input, expected) {
  return execute(
    { id: 'test', surface, input: tagged(input), expected: tagged(expected) },
    new Map(),
    new Map(),
  );
}

test('schema references percent-decode before JSON Pointer tokenization', () => {
  const references = [
    ['#/$defs/a%20b', 'a b'],
    ['#/$defs/a b', 'a b'],
    ['#/$defs/a%7E1b', 'a/b'],
    ['#/$defs/caf%C3%A9', 'café'],
    ['#/$defs/100%25', '100%'],
    ['#%2F$defs%2Ftarget', 'target'],
  ];
  const expected = { verdict: 'valid', valid: true };
  for (const [ref, name] of references) {
    const input = { schema: { $defs: { [name]: true }, $ref: ref }, instance: null };
    assert.equal(runCase('schema.validate_instance', input, expected).agree, true, ref);
  }
});

test('schema references deny malformed percent escapes and invalid UTF-8', () => {
  const expected = { verdict: 'invalid', code: 'schema_keyword_not_allowed' };
  for (const ref of ['#/$defs/%', '#/$defs/%2', '#/$defs/%GG', '#/$defs/%FF', '#/$defs/%C0%AF']) {
    const input = { schema: { $ref: ref }, instance: null };
    assert.equal(runCase('schema.validate_instance', input, expected).agree, true, ref);
  }
});

test('the aggregate report requires every case in its corpus group exactly once', () => {
  const corpus = api.loadCorpus(corpusFiles()).value;
  const results = api.runCorpus(corpus).value;
  const [first, second, ...rest] = results;
  const [row, ...remaining] = first;
  const invalid = { ok: false, error: { code: 'invalid_type', subject: [] } };

  assert.equal(api.buildReport(corpus, results).value.agreement, true);
  for (const rows of [
    [first],
    [[row, row, ...remaining.slice(1)], second, ...rest],
    [[{ ...row, caseId: 'foreign' }, ...remaining], second, ...rest],
    [second, first, ...rest],
  ]) {
    assert.deepEqual(api.buildReport(corpus, rows), invalid);
  }
});

test('plain strings compare exactly and byte projections accept base64url', () => {
  assert.equal(runCase('json.decode', { text: '"A"' }, { verdict: 'valid', value: 'A' }).agree, true);
  assert.equal(runCase('json.decode', { text: '"A"' }, { verdict: 'valid', value: 'QQ' }).agree, false);
  for (const decoded of ['A', 'QQ']) {
    assert.equal(runCase('base64url.decode', { base64url: 'QQ' }, { verdict: 'valid', decoded }).agree, true);
  }
});

test('--results executes each case once and exits on the emitted verdicts', () => {
  const scratch = mkdtempSync(join(tmpdir(), 'conformance-coverage-'));
  try {
    const cli = fileURLToPath(new URL('../../dist/kit/cli.mjs', import.meta.url));
    const run = spawnSync(process.execPath, [cli, '--results', '--corpus', corpusPath], {
      encoding: 'utf8',
      env: { NODE_V8_COVERAGE: scratch },
      maxBuffer: 10_000_000,
    });
    assert.equal(run.status, 0, run.stderr);
    const certified = readFileSync(new URL('../../spec/conformance/certified-results.json', import.meta.url), 'utf8');
    assert.ok(run.stdout === certified, 'results differ from the certified Elixir results');
    const document = JSON.parse(run.stdout);
    const coverage = readdirSync(scratch).flatMap(file =>
      JSON.parse(readFileSync(join(scratch, file), 'utf8')).result);
    const dispatch = coverage
      .filter(script => script.url.endsWith('/runner.js') || script.url.endsWith('/runner.ts'))
      .flatMap(script => script.functions)
      .find(entry => entry.functionName === 'dispatch');
    assert.equal(dispatch?.ranges[0].count, document.results.length);
  } finally {
    rmSync(scratch, { force: true, recursive: true });
  }
});

test('the compatibility facade preserves the empty inventory subject', () => {
  const path = new URL('../../priv/examples/echo-deployment.json', import.meta.url);
  const deployment = api.decodeDeployment(readFileSync(path)).value;
  const value = { ...deployment.value, build_identities: [] };

  assert.deepEqual(api.verifyCompatibility({ ...deployment, value }, { identities: [] }), {
    ok: false,
    error: { code: 'invalid_cardinality', subject: ['build_identities'] },
  });
});

test('canonical encoding stops at the byte ceiling before encoding later values', () => {
  const string = { t: 'str', v: '\u0001'.repeat(100_000) };
  const tail = { t: 'int', v: Number.MAX_SAFE_INTEGER + 1 };
  const input = { t: 'arr', v: [...Array(9).fill(string), tail] };

  assert.deepEqual(encode(input), { ok: false, e: 'ceiling:bytes' });
});

test('canonical encoding charges UTF-8, escapes, member names, and punctuation', () => {
  const value = tagged({ é: ['𐀀\u0001', null] });
  const expected = '{"é":["𐀀\\u0001",null]}';
  const limit = Buffer.byteLength(expected);

  assert.deepEqual(encode(value, { bytes: limit }), { ok: true, v: expected });
  assert.deepEqual(encode(value, { bytes: limit - 1 }), { ok: false, e: 'ceiling:bytes' });
});
