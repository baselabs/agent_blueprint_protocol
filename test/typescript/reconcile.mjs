// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { KNOWN_EVIDENCE_SURFACES, reconcile, decodeBlueprint, decodeDeployment } from '../../verifier/facade.ts';

function clockVectorTimestamp(value) {
  if (typeof value === 'string') return value;
  const [year, monthAndTime] = value;
  return `${String(year).padStart(4, '0')}-${monthAndTime}`;
}

test('reconcile reports all three host-owned time facts in the declared order', () => {
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeBlueprint(row.input.blueprint);
  const deployment = decodeDeployment(row.input.deployment);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);
  const host = row.input.inputs;
  const result = reconcile(blueprint.value, deployment.value, {
    hostBounds: host.host_bounds, support: { revisions: new Set([1]), coreFields: new Set(), registry: {}, schemas: {} }, keys: [],
    protectedClamp: host.protected_clamp,
    observations: { now: null, maxAttestationAgeMs: null, observed: {} },
  });
  assert.equal(result.ok, true);
  assert.deepEqual(result.value.not_verified.slice(0, 10), [
    'tenancy', 'live_policy', 'authority', 'effect_ownership', 'execution', 'billing',
    'evaluation_truth', 'signature_created_at', 'lifecycle_state', 'signature_time_validity',
  ]);
  assert.equal(KNOWN_EVIDENCE_SURFACES.signature_time_validity, 'signature_time_validity');
});

test('reconcile credits only descriptors it actually compares', () => {
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeBlueprint(row.input.blueprint);
  const deployment = decodeDeployment(row.input.deployment);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);
  const bindings = JSON.parse(row.input.deployment).tool_bindings;
  assert.ok(bindings.length > 0);
  const observed = Object.fromEntries(bindings.map(binding => [
    binding.logical_operation, binding.descriptor_digest,
  ]));
  const options = {
    hostBounds: row.input.inputs.host_bounds,
    support: { revisions: new Set([1]), coreFields: new Set(), registry: {}, schemas: {} },
    keys: [],
    protectedClamp: row.input.inputs.protected_clamp,
    observations: { now: null, maxAttestationAgeMs: null, observed },
  };

  const compared = reconcile(blueprint.value, deployment.value, options);
  assert.equal(compared.ok, true);
  assert.ok(compared.value.checks.find(check => check.surface === 'bind')
    .detail.checked.includes('binding_descriptors'));

  Object.defineProperty(observed, bindings[0].logical_operation, { enumerable: false });
  const skipped = reconcile(blueprint.value, deployment.value, options);
  assert.equal(skipped.ok, true);
  assert.ok(skipped.value.not_verified.includes('binding_descriptors'));
});

test('revision 2 exposes the same core members as revision 1', async () => {
  const { blueprintMembers, deploymentMembers } = await import('../../verifier/index.ts');
  for (const members of [blueprintMembers, deploymentMembers]) {
    assert.equal(members(1).ok, true);
    assert.deepEqual(members(2), members(1));
  }
});

test('checked decoders use the same bounds option as permissive decoders', async () => {
  const { decodeCheckedBlueprint, decodeCheckedDeployment } = await import('../../verifier/index.ts');
  const options = { bounds: { bytes: 100 } };
  for (const [kind, decode, decodeChecked] of [
    ['blueprint', decodeBlueprint, decodeCheckedBlueprint],
    ['deployment', decodeDeployment, decodeCheckedDeployment],
  ]) {
    const bytes = readFileSync(`priv/examples/echo-${kind}.json`);
    assert.equal(decode(bytes, options).error.code, 'ceiling:bytes');
    assert.deepEqual(decodeChecked(bytes, options), decode(bytes, options));
  }
});

test('partial binding neither establishes completeness nor effect recovery', async () => {
  const { contentDigest } = await import('../../verifier/deployment.ts');
  const { encode } = await import('../../verifier/canonical.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const { input } = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeBlueprint(input.blueprint);
  const value = JSON.parse(input.deployment);
  assert.ok(value.tool_bindings.some(binding => binding.logical_operation === 'record_summary'));
  value.tool_bindings = value.tool_bindings.filter(binding => binding.logical_operation !== 'record_summary');
  value.deployment_digest = contentDigest({ value: tagged(value) });
  const deployment = decodeDeployment(encode(tagged(value)).v);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);
  const observed = Object.fromEntries(value.tool_bindings.map(binding => [
    binding.logical_operation, binding.descriptor_digest,
  ]));

  const result = reconcile(blueprint.value, deployment.value, {
    hostBounds: input.inputs.host_bounds,
    support: { revisions: new Set([1]), coreFields: new Set(), registry: {}, schemas: {} },
    keys: [],
    protectedClamp: input.inputs.protected_clamp,
    observations: { now: '2026-08-21T00:00:00Z', maxAttestationAgeMs: 86_400_000, observed },
  });
  assert.equal(result.ok, true);
  const binding = result.value.checks.find(check => check.surface === 'bind');
  assert.ok(binding.detail.checked.includes('binding_descriptors'));
  assert.equal(binding.verified, false);
  assert.deepEqual(binding.detail.not_verified, ['binding_completeness', 'effect_recovery']);
  assert.ok(result.value.not_verified.includes('binding_completeness'));
  assert.ok(result.value.not_verified.includes('effect_recovery'));
});

test('reconcile credits staleness only when the binding stage used a clock', () => {
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeBlueprint(row.input.blueprint);
  const deployment = decodeDeployment(row.input.deployment);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);
  let clockReads = 0;
  const result = reconcile(blueprint.value, deployment.value, {
    hostBounds: row.input.inputs.host_bounds,
    support: { revisions: new Set([1]), coreFields: new Set(), registry: {}, schemas: {} },
    keys: [],
    protectedClamp: row.input.inputs.protected_clamp,
    observations: {
      get now() { return clockReads++ === 0 ? null : '2026-08-21T00:00:00Z'; },
      maxAttestationAgeMs: 86_400_000,
      observed: {},
    },
  });
  assert.equal(result.ok, true);
  assert.ok(result.value.not_verified.includes('binding_staleness'));
  assert.equal(clockReads, 1);
});

test('binding compares four-digit years in order and rejects invalid observation clocks', async () => {
  const { decode: decodeBinding, verifyBinding } = await import('../../verifier/deployment.ts');
  const { decode: decodeCore } = await import('../../verifier/blueprint.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeCore(row.input.blueprint);
  const deployment = decodeBinding(row.input.deployment);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);

  const vectors = JSON.parse(readFileSync('test/support/binding_clock_vectors.json', 'utf8'));
  const attestedAt = clockVectorTimestamp(vectors.attested_at);
  const bindings = deployment.v.value.v.find(([name]) => name === 'tool_bindings')[1].v;
  assert.ok(bindings.length > 0);
  for (const binding of bindings) {
    binding.v.find(([name]) => name === 'attested_at')[1].v = attestedAt;
  }

  for (const { now: timestamp, code } of vectors.cases) {
    const now = clockVectorTimestamp(timestamp);
    const result = verifyBinding(deployment.v, blueprint.v, {
      now, maxAttestationAgeMs: vectors.max_attestation_age_ms, observed: {},
    });
    assert.equal(result.ok ? null : result.e, code, now);
  }
});

test('negotiation and binding deny artifacts outside their implemented revision rules', async () => {
  const { decode: decodeBinding, verifyBinding } = await import('../../verifier/deployment.ts');
  const { decode: decodeCore } = await import('../../verifier/blueprint.ts');
  const { negotiate } = await import('../../verifier/negotiation.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeCore(row.input.blueprint);
  const deployment = decodeBinding(row.input.deployment);
  const support = { revisions: new Set([1, 2]), coreFields: new Set(), registry: {}, schemas: {} };
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);
  assert.equal(negotiate(deployment.v.value, support).ok, true);
  assert.equal(verifyBinding(deployment.v, blueprint.v, {
    now: null, maxAttestationAgeMs: null, observed: {},
  }).ok, true);

  deployment.v.value.v.find(([name]) => name === 'protocol_revision')[1].v = 2;
  assert.equal(negotiate(deployment.v.value, support).e, 'protocol_revision_unsupported');
  assert.equal(verifyBinding(deployment.v, blueprint.v, {
    now: null, maxAttestationAgeMs: null, observed: {},
  }).e, 'protocol_revision_unsupported');
});

test('canonical encoding bounds emitted numeric tokens', async () => {
  const { encode, verify } = await import('../../verifier/canonical.ts');
  const { decode } = await import('../../verifier/decode.ts');
  for (const [value, token] of [
    [{ t: 'int', v: 123 }, '123'],
    [{ t: 'float', v: -1e22 }, '-1e+22'],
    [{ t: 'float', v: 1.5e-7 }, '1.5e-7'],
  ]) {
    const input = { t: 'obj', v: [['n', value]] };
    const accepted = encode(input, { number_lexeme: token.length });
    assert.deepEqual(accepted, { ok: true, v: `{"n":${token}}` });
    assert.equal(verify(accepted.v, { number_lexeme: token.length }).ok, true);
    assert.deepEqual(encode(input, { number_lexeme: token.length - 1 }), {
      ok: false, e: 'ceiling:number_lexeme',
    });
  }

  const text = String.raw`{"123":[2,"\"99.0e+99",{"x":-1E+22},-0]}`;
  assert.equal(decode(text, { number_lexeme: 6 }).ok, true);
  for (const [input, limit] of [[text, 5], ['-1.0e+22', 6], ['-0', 1]]) {
    assert.deepEqual(decode(input, { number_lexeme: limit }), {
      ok: false, e: 'ceiling:number_lexeme',
    });
  }
});

test('procedure coverage edges must satisfy an explicit relation target', async () => {
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/procedure-verify.json', 'utf8'));
  const row = cases.find(row => row.id === 'procedure-covered-instance');
  const { contentDigest } = await import('../../verifier/deployment.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const { encode } = await import('../../verifier/canonical.ts');
  const { verify, NAMESPACE } = await import('../../verifier/procedure.ts');
  const { createHash } = await import('node:crypto');
  const value = JSON.parse(row.input.text);
  const body = value.extensions.critical[NAMESPACE];
  const part = body.instances.find(instance => instance.binds?.length);
  const whole = body.instances.find(instance => instance.id === part.binds[0].target);
  const role = body.profile.roles.find(role => role.role === part.role);
  const rule = { relation: 'part_of', target_role: whole.role, min: 1, max: 1 };
  role.relations = [rule];

  const check = () => {
    value.deployment_digest = contentDigest({ value: tagged(value) });
    const profile = encode(tagged(body.profile));
    assert.equal(profile.ok, true);
    const profileDigest = 'sha-256:' + createHash('sha256').update(profile.v).digest('base64url');
    const inputs = {
      ...row.input.inputs, documents: {}, accepted_profiles: [profileDigest],
      inventory: { ...row.input.inputs.inventory, manifest_digest: value.deployment_digest },
    };
    return verify({ value: tagged(value) }, inputs);
  };

  assert.equal(check().ok, true);
  rule.target_role = part.role;
  assert.deepEqual(check(), {
    ok: false, e: 'invalid_constraint', subject: ['instances', part.id, 'binds'],
  });
});

test('predicate refuses duplicate members before resolving paths', async () => {
  const { evaluate } = await import('../../verifier/predicate.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const duplicate = { t: 'obj', v: [['name', tagged(1)], ['name', tagged(1)]] };
  const predicate = tagged({ op: 'eq', path: ['input'], value: 1 });
  const malformed = { t: 'obj', v: predicate.v.map(([name, value]) => [
    name, name === 'value' ? duplicate : value,
  ]) };
  assert.deepEqual(evaluate(malformed, new Map()), { ok: false, e: 'invalid_type' });
  assert.deepEqual(evaluate(predicate, new Map([['input', tagged(1)], ['config', duplicate]])), {
    ok: false, e: 'invalid_type',
  });
});

test('constructed predicates reach the predicate node ceiling', async () => {
  const { evaluate, validate } = await import('../../verifier/predicate.ts');
  const { arr, int, obj, str } = await import('../../verifier/value.ts');
  const negate = predicate => obj([['op', str('not')], ['args', arr([predicate])]]);
  let predicate = obj([
    ['op', str('eq')], ['path', arr([str('input')])], ['value', int(1)],
  ]);
  const ports = new Map([['input', int(1)]]);
  for (let i = 0; i < 255; i++) predicate = negate(predicate);

  assert.deepEqual(validate(predicate, ['input']), { ok: true });
  assert.deepEqual(evaluate(predicate, ports), { ok: true, v: false });

  const overflow = negate(predicate);
  const denial = { ok: false, e: 'predicate_nodes_exceeded' };
  assert.deepEqual(validate(overflow, ['input']), denial);
  assert.deepEqual(evaluate(overflow, ports, ['input']), denial);
});

test('an output schema assertion cannot target an input port', async () => {
  const { fromValue } = await import('../../verifier/blueprint.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const blueprint = JSON.parse(readFileSync('priv/examples/echo-blueprint.json', 'utf8'));
  const assertion = blueprint.evaluation_assertions.find(item => item.kind === 'output_schema');
  assert.equal(fromValue(tagged(blueprint)).ok, true);
  assertion.port = blueprint.input_ports[0].name;
  assert.equal(fromValue(tagged(blueprint)).e, 'invalid_constraint');
});

test('schema-pinned extension bodies still deny forbidden member names', async () => {
  const { contentDigest, fromValue } = await import('../../verifier/deployment.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const { hash, toTagged } = await import('../../verifier/digest.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/reconcile.json', 'utf8'));
  const row = cases.find(row => row.id === 'reconcile-unsigned');
  const blueprint = decodeBlueprint(row.input.blueprint);
  const deployment = decodeDeployment(row.input.deployment);
  assert.equal(blueprint.ok, true);
  assert.equal(deployment.ok, true);

  const namespace = 'example.demo/x';
  const schema = { type: 'object' };
  const schemaDigest = toTagged(hash('extension_schema', Buffer.from(JSON.stringify(schema))));
  const payload = { tenant_id: 'example' };
  const value = { ...deployment.value.value, extensions: { critical: { [namespace]: payload }, optional: {} } };
  value.deployment_digest = contentDigest({ value: tagged(value) });
  const support = {
    revisions: new Set([1]), coreFields: new Set(),
    registry: { [namespace]: { owner: 'Example', criticality: 'critical', state: 'active', schemaDigest } },
    schemas: { [namespace]: schema },
  };
  assert.equal(fromValue(tagged(value), { authoredExtensions: [namespace] }).e, 'forbidden_portable_value');
  assert.deepEqual(reconcile(blueprint.value, { ...deployment.value, value }, {
    hostBounds: row.input.inputs.host_bounds, support, keys: [],
    protectedClamp: row.input.inputs.protected_clamp,
    observations: { now: null, maxAttestationAgeMs: null, observed: {} },
  }), { ok: false, error: { code: 'forbidden_portable_value', subject: ['deployment'] } });
});

test('receipt issuer attribution requires issuer-scoped keys', async () => {
  const { decode, verifyCommitment } = await import('../../verifier/federation.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/federation-verify_commitment.json', 'utf8'));
  const row = cases.find(row => row.id === 'commitment-valid');
  const envelope = decode(row.input.envelope);
  assert.equal(envelope.ok, true);
  const issuer = JSON.parse(row.input.envelope).issuer;
  const keys = row.input.context.keys.map(key => ({
    keyId: key.key_id, key: Buffer.from(key.key, 'base64url'),
  }));
  const context = { keys, issuer, issuerKeySets: null, priorReceipts: [] };
  const flat = verifyCommitment(envelope.v, context);
  assert.equal(flat.ok, true);
  assert.equal(flat.v.verifiedIssuer, null);
  const scoped = verifyCommitment(envelope.v, { ...context, issuerKeySets: { [issuer]: keys } });
  assert.equal(scoped.ok, true);
  assert.equal(scoped.v.verifiedIssuer, issuer);
});

test('a signed receipt cannot use a checkpoint state in the terminal field', async () => {
  const envelope = JSON.parse(readFileSync('priv/examples/federation-envelope.json', 'utf8'));
  const { terminalCommitment, verifyCommitment } = await import('../../verifier/federation.ts');
  const { hash, toTagged } = await import('../../verifier/digest.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const { encode } = await import('../../verifier/canonical.ts');
  const { generateKeyPairSync, sign } = await import('node:crypto');
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const jcs = value => {
    const result = encode(tagged(value));
    assert.equal(result.ok, true);
    return result.v;
  };

  const check = (terminalState, window = {}) => {
    envelope.terminal_state = terminalState;
    const commitment = terminalCommitment({ value: tagged(envelope) });
    assert.equal(commitment.ok, true);
    envelope.evidence_receipt.terminal_commitment = toTagged(commitment.v);
    delete envelope.evidence_receipt.signature;
    const digest = toTagged(hash('federation_envelope', Buffer.from(jcs(envelope))));
    const header = { alg: 'Ed25519', b64: false, crit: ['b64'], kid: 'receipt' };
    const attrs = {
      algorithm: 'Ed25519', content_digest: digest,
      created_at: clockVectorTimestamp([100, '01-01T00:00:00Z']),
      key_id: 'receipt', purpose: 'federation-envelope',
    };
    const input = Buffer.from(jcs(header)).toString('base64url') + '.' + jcs(attrs);
    envelope.evidence_receipt.signature = {
      protected: header, signed_attributes: attrs,
      signature: sign(null, Buffer.from(input), privateKey).toString('base64url'),
    };
    return verifyCommitment({ value: tagged(envelope) }, {
      keys: [{ keyId: 'receipt', key: Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url') }],
      issuerKeySets: null, priorReceipts: [], ...window,
    });
  };

  assert.equal(check('completed').ok, true);
  const previousYearEnd = clockVectorTimestamp([99, '12-31T23:59:59Z']);
  assert.equal(check('completed', { createdBefore: previousYearEnd }).e, 'invalid_constraint');
  assert.equal(check('completed', { createdAfter: previousYearEnd }).ok, true);
  assert.equal(check('working').e, 'invalid_constraint');
});

test('carrier ceilings apply to unrelated metadata before projection', async () => {
  const { fromA2aCarrier, fromMcpCarrier } = await import('../../verifier/federation.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/federation-decode.json', 'utf8'));
  for (const [read, member, meta] of [
    [fromA2aCarrier, 'from_a2a_carrier', 'metadata'],
    [fromMcpCarrier, 'from_mcp_carrier', '_meta'],
  ]) {
    const row = cases.find(row => row.input[member] && row.expected.verdict === 'valid');
    const carrier = row.input[member];
    assert.equal(read(tagged(carrier)).ok, true);
    carrier[meta].unrelated = Array(10_001).fill(null);
    assert.equal(read(tagged(carrier)).e, 'ceiling:items');
  }
});

test('receipt checks require complete prior facts and compare string pins', async () => {
  const { decode, verifyCommitment } = await import('../../verifier/federation.ts');
  const data = JSON.parse(readFileSync('priv/conformance/cases/federation-verify_commitment.json', 'utf8'));
  const row = data.cases.find(row => row.id === 'commitment-valid');
  const envelope = decode(row.input.envelope);
  assert.equal(envelope.ok, true);
  const { audience } = JSON.parse(row.input.envelope);
  const keys = row.input.context.keys.map(key => ({
    keyId: key.key_id, key: Buffer.from(key.key, 'base64url'),
  }));
  const base = { keys, issuerKeySets: null, priorReceipts: [] };
  assert.equal(verifyCommitment(envelope.v, { ...base, priorReceipts: [{}] }).e, 'invalid_type');
  assert.equal(verifyCommitment(envelope.v, { ...base, priorReceipts: [{
    taskIdentity: 'different-task', terminalState: 'completed',
    terminalCommitment: { algorithm: 'sha-256', bytes: Buffer.alloc(1) },
  }] }).e, 'invalid_type');
  assert.equal(verifyCommitment(envelope.v, { ...base, audience }).ok, true);
  assert.equal(verifyCommitment(envelope.v, { ...base, audience: 'different' }).e, 'audience_mismatch');
});

test('key-shaped compatibility reference names deny portability', async () => {
  const { fromValue } = await import('../../verifier/federation.ts');
  const { tagged } = await import('../../verifier/plain.ts');
  const envelope = JSON.parse(readFileSync('priv/examples/federation-envelope.json', 'utf8'));
  assert.equal(fromValue(tagged(envelope)).ok, true);
  envelope.compatibility_reference[0].name = 'ab'.repeat(32);
  assert.equal(fromValue(tagged(envelope)).e, 'forbidden_portable_value');
});

test('host registrations cannot admit a Procedure under an unregistered protocol namespace', async () => {
  const { negotiate } = await import('../../verifier/facade.ts');
  const { hash, toTagged } = await import('../../verifier/digest.ts');
  const deployment = decodeDeployment(readFileSync('priv/examples/echo-deployment.json', 'utf8'));
  assert.equal(deployment.ok, true);
  const namespace = 'io.github.baselabs.alternate/procedure';
  const schema = { type: 'object' };
  const schemaDigest = toTagged(hash('extension_schema', Buffer.from(JSON.stringify(schema))));
  const value = { ...deployment.value.value, extensions: { critical: { [namespace]: {} }, optional: {} } };
  const support = {
    revisions: new Set([1]), coreFields: new Set(),
    registry: { [namespace]: { owner: 'Example', criticality: 'critical', state: 'active', schemaDigest } },
    schemas: { [namespace]: schema },
  };
  const result = negotiate({ ...deployment.value, value }, support);
  assert.equal(result.ok, false);
  assert.equal(result.error.code, 'extension_unknown_critical');
});

test('artifact CLI denies invalid terminal signatures and requires supplied public keys', async (t) => {
  const { mkdtempSync, rmSync, writeFileSync } = await import('node:fs');
  const { join } = await import('node:path');
  const { tmpdir } = await import('node:os');
  const { spawnSync } = await import('node:child_process');
  const { cases } = JSON.parse(readFileSync('priv/conformance/cases/federation-verify_commitment.json', 'utf8'));
  const directory = mkdtempSync(join(tmpdir(), 'federation-artifact-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const file = join(directory, 'receipt.json');
  const keysFile = join(directory, 'keys.json');
  const run = (...args) => {
    const result = spawnSync(process.execPath, ['verifier/cli.ts', '--artifact', file, ...args], { encoding: 'utf8' });
    assert.equal(result.error, undefined);
    return [result.status, JSON.parse(result.stdout)];
  };

  const valid = cases.find(row => row.id === 'commitment-valid');
  writeFileSync(file, valid.input.envelope);
  writeFileSync(keysFile, JSON.stringify({ keys: valid.input.context.keys }));
  const [untrustedStatus, untrusted] = run();
  assert.equal(untrustedStatus, 1);
  assert.equal(untrusted.federation, 'signature_key_unsupported');

  const [trustedStatus, trusted] = run('--keys', keysFile);
  assert.equal(trustedStatus, 0);
  assert.equal(trusted.kind, 'federation');

  const bad = cases.find(row => row.id === 'commitment-signature-invalid');
  writeFileSync(file, bad.input.envelope);
  writeFileSync(keysFile, JSON.stringify({ keys: bad.input.context.keys }));
  const [invalidStatus, invalid] = run('--keys', keysFile);
  assert.equal(invalidStatus, 1);
  assert.equal(invalid.federation, 'signature_not_verified');
});
