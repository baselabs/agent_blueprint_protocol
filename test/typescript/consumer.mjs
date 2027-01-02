// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import {createHash, createPrivateKey, createPublicKey, sign as ed25519Sign} from "node:crypto";
import assert from 'node:assert/strict';
import { readFileSync,readdirSync,existsSync } from 'node:fs';
import { join } from 'node:path';
import * as api from '@agent-blueprint-protocol/verifier';
const root=process.argv[2];
const example=name=>readFileSync(join(root,'priv','examples',name));
const value=r=>{assert.equal(r.ok,true,JSON.stringify(r));return r.value;};
const blueprint=value(api.decodeBlueprint(example('echo-blueprint.json')));
const deployment=value(api.decodeDeployment(example('echo-deployment.json')));
value(api.decodeFederationEnvelope(example('federation-envelope.json')));
value(api.canonicalBytes(blueprint));
const support={revisions:new Set([1]),coreFields:new Set(),registry:{},schemas:{}};
value(api.negotiate(blueprint,support));
for(const path of ['blueprint','deployment','both']) {
  const rows=JSON.parse(readFileSync(join(root,'priv/conformance/cases/negotiation-negotiate.json'))).cases.filter(row=>row.id.startsWith('negotiation-unknown-optional-'+path+'-'));
  for(const row of rows){const outcome=value(api.negotiate({kind:'blueprint',value:row.input.artifact},support));assert.deepEqual(outcome.optionalRetained,[]);assert.deepEqual(outcome.quarantinedExtensions,['com.example.z/y']);}
}
const composed=JSON.parse(readFileSync(join(root,'priv/conformance/cases/reconcile.json'))).cases;
for(const row of composed.filter(row=>/^reconcile-signature-(blueprint|deployment)-/.test(row.id)&&row.expected.verdict==='invalid'&&row.expected.subject.length===4)) {
  const side=row.expected.subject[0];const result=(side==='blueprint'?api.decodeBlueprint:api.decodeDeployment)(Buffer.from(row.input[side]));
  assert.equal(result.ok,false,row.id);assert.deepEqual(result.error.subject,row.expected.subject.slice(1),row.id);
}
const bounds={...deployment.value.host_bounds,classification_ceiling:{ordinal:'internal',markers:[]}};
value(api.intersect({blueprint:bounds,deployment:bounds,host:bounds,protectedClamp:'acknowledge'}));
const permissiveEvidence = value(api.verifyCompatibility(deployment, { identities: deployment.value.build_identities }));
value(api.reconcile(blueprint,deployment,{hostBounds:bounds,support,keys:[],protectedClamp:'acknowledge',observations:{now:null,maxAttestationAgeMs:null,observed:{}}}));
assert.equal(api.reconcile(blueprint,deployment,{hostBounds:bounds,support,keys:[],protectedClamp:'acknowledge',observations:{now:'invalid',maxAttestationAgeMs:10,observed:{}}}).ok,false);
const procedures=JSON.parse(readFileSync(join(root,'priv/conformance/cases/procedure-verify.json'))).cases;
for(const row of procedures) {
  const decoded=api.decodeDeployment(row.input.text);
  const result=decoded.ok?api.verifyProcedure(decoded.value,row.input.inputs):decoded;
  assert.equal(result.ok,row.expected.verdict==='valid',row.id);
  if(result.ok)assert.deepEqual(result.value,row.expected.evidence,row.id);
  else {assert.equal(result.error.code,row.expected.code,row.id);assert.deepEqual(result.error.subject,row.expected.subject,row.id);}
}
const procedureCase=procedures.find(row=>row.id==='procedure-valid');
const procedureDeployment=value(api.decodeDeployment(procedureCase.input.text));
const forgedProcedure={...procedureDeployment,value:{...procedureDeployment.value,deployment_digest:deployment.contentDigest}};
assert.equal(api.verifyProcedure(forgedProcedure,procedureCase.input.inputs).error.code,'digest_mismatch');
for(const documents of [false,[],1,null]) {
  const denied=api.verifyProcedure(procedureDeployment,{...procedureCase.input.inputs,documents});
  assert.equal(denied.ok,false,'malformed procedure documents');
  assert.equal(denied.error.code,'invalid_type');
  assert.deepEqual(denied.error.subject,['inputs']);
}
// These API boundary values exceed the corpus JSON object's 1,000-member ceiling.
for(const count of [1024,1025]) {
  const documents=Object.fromEntries(Array.from({length:count},(_,i)=>[String(i),false]));
  const result=api.verifyProcedure(procedureDeployment,{...procedureCase.input.inputs,documents});
  assert.equal(result.ok,count===1024,'host document input count '+count);
  if(!result.ok)assert.deepEqual(result.error,{code:'invalid_type',subject:['inputs']});
}
const procedureSupport={...support,schemas:{[api.procedureNamespace()]:value(api.procedureSchema())}};
const procedureOptions={hostBounds:bounds,support:procedureSupport,keys:[],protectedClamp:'acknowledge',observations:{now:null,maxAttestationAgeMs:null,observed:{}}};
assert.equal(api.reconcile(blueprint,procedureDeployment,procedureOptions).error.code,'binding_incomplete');
const procedureEvidence=value(api.reconcile(blueprint,procedureDeployment,{...procedureOptions,procedure:procedureCase.input.inputs}));
assert.ok(procedureEvidence.checks.some(check=>check.surface==='procedure'));
assert.ok(procedureEvidence.not_verified.includes('identity_validity'));
for(const [commitment,document] of Object.entries(procedures.find(row=>row.id==='procedure-configuration').input.inputs.documents))assert.equal(value(api.procedureDocumentCommitment(document)),commitment);
const shared=procedures.find(row=>row.id==='procedure-dag-sharing');
const childViews=shared.input.inputs.children.map(text=>value(api.decodeDeployment(text)));
value(api.verifyProcedure(value(api.decodeDeployment(shared.input.text)),{...shared.input.inputs,children:childViews}));
assert.equal(value(api.federationMapping()).length,23);
assert.equal(value(api.federationMappingIdentity()),'sha-256:4MYCdBdV__u-TTsGPJ5QdpHq_irb4PxhHRBdm64jjPg');
if(existsSync('expected-mapping.json'))assert.deepEqual(value(api.federationMapping()),JSON.parse(readFileSync('expected-mapping.json','utf8')));
const commitments=JSON.parse(readFileSync(join(root,'priv/conformance/cases/federation-verify_commitment.json'))).cases;
const receiptCase=commitments.find(row=>row.id==='commitment-valid');
const receipt=value(api.decodeFederationEnvelope(receiptCase.input.envelope));
const keys=receiptCase.input.context.keys.map(key=>({
  keyId:key.key_id,algorithm:'ed25519',key:Buffer.from(key.key,'base64url'),
}));
const fact=value(api.verifyCommitment(receipt,{keys}));
assert.deepEqual(fact,{
  taskIdentity:receipt.value.task_identity,
  terminalState:receipt.value.terminal_state,
  terminalCommitment:receipt.value.evidence_receipt.terminal_commitment,
  verifiedIssuer:null,
});
assert.equal(value(api.terminalCommitment(receipt)),fact.terminalCommitment);
assert.deepEqual(value(api.verifyCommitment(receipt,{keys,priorReceipts:[fact]})),fact);
for(const [encode,decode] of [[api.toMcpCarrier,api.fromMcpCarrier],[api.toA2aCarrier,api.fromA2aCarrier]]) {
  const restored=value(decode(value(encode(receipt))));
  assert.deepEqual(restored.canonicalBytes,receipt.canonicalBytes);
  assert.deepEqual(value(api.verifyCommitment(restored,{keys})),fact);
}
const signatures=JSON.parse(readFileSync(join(root,'priv/conformance/cases/signature-verify.json'))).cases;
const valid=signatures.find(c=>c.expected.verdict==='valid');
value(api.verifySignature(JSON.parse(valid.input.entry),valid.input.keys.map(k=>({keyId:k.key_id,algorithm:'ed25519',key:Buffer.from(k.key,'base64url')}))));
const files=new Map();function walk(path,prefix=''){for(const entry of readdirSync(path,{withFileTypes:true})){const name=prefix+entry.name;if(entry.isDirectory())walk(join(path,entry.name),name+'/');else files.set(name,readFileSync(join(path,entry.name)));}}
walk(join(root,'priv/conformance'));
const corpus=value(api.loadCorpus(files));
const run=value(api.runCorpus(corpus));assert.equal(value(api.buildReport(corpus,run)).agreement,true);
assert.equal(value(api.buildResultsDocument(corpus)).results.length,corpus.totalCases);
await assert.rejects(import('@agent-blueprint-protocol/verifier/dist/verifier/blueprint.js'),e=>e.code==='ERR_PACKAGE_PATH_NOT_EXPORTED'||/ERR_PACKAGE_PATH_NOT_EXPORTED|Cannot find module/.test(e.message));
const malformed=[undefined,null,true,1,NaN,Infinity,'',[],{},()=>{},Symbol(),new Uint8Array(),{value:null},new Proxy({},{get(){throw Error('access');}})];
const cyclic={};cyclic.value=cyclic;malformed.push(cyclic);
let seed=73;
for(let i=0;i<256;i++) {seed=(Math.imul(seed,1664525)+1013904223)>>>0;const sample=malformed[seed%14];malformed.push(i%3===0?{value:sample,bounds:{depth:sample}}:i%3===1?[sample,{hostBounds:sample}]:String.fromCharCode(seed%65536));}
for(const [name,fn] of Object.entries(api).filter(([name,value])=>typeof value==='function'&&name!=='procedureNamespace'))for(const input of malformed){const r=fn(input,input,input);assert.ok(r&&typeof r.ok==='boolean',name);if(!r.ok)assert.ok(typeof r.error.code==='string'&&Array.isArray(r.error.subject),name);}

assert.equal(value(api.widens(bounds, bounds)), false);
assert.equal(value(api.widens({ ...bounds, max_attempts: 1 }, bounds)), false);
assert.equal(value(api.widens(bounds, { ...bounds, max_attempts: 1 })), true);
assert.equal(value(api.widens({ ...bounds, max_attempts: 0 }, bounds)), true);
assert.equal(value(api.widens(bounds, { ...bounds, max_attempts: 0 })), true);
assert.equal(value(api.widens({ ...bounds, max_cost: { ...bounds.max_cost, currency: 'EUR' } }, bounds)), true);

const instanceSchema = {type: 'object', properties: {name: {type: 'string'}}, required: ['name']};
assert.equal(value(api.validateSchemaInstance(instanceSchema, {name: 'Ada'})), true);
assert.equal(api.validateSchemaInstance(instanceSchema, {name: 42}).ok, false);
const nameIsAda = {op: 'eq', path: ['request', 'name'], value: 'Ada'};
assert.equal(value(api.evaluatePredicate(nameIsAda, [{name: 'request', value: {name: 'Ada'}}])), true);
assert.equal(value(api.evaluatePredicate(nameIsAda, [{name: 'request', value: {name: 'Grace'}}])), false);
assert.equal(api.evaluatePredicate(nameIsAda, [
  {name: 'request', value: {name: 'Ada'}}, {name: 'request', value: {name: 'Grace'}},
]).error.code, 'duplicate_member');
let getterReads = 0;
const accessor = {get name() { getterReads++; return 'Ada'; }};
assert.equal(api.validateSchemaInstance(instanceSchema, accessor).error.code, 'invalid_type');
assert.equal(getterReads, 0);

const incoming = example('echo-blueprint.json');
const checked = value(api.decodeCheckedBlueprint(incoming));
const firstSnapshot = value(api.blueprintSnapshot(checked));
assert.equal(firstSnapshot.source, 'received_bytes');
assert.equal(firstSnapshot.contentDigest, blueprint.contentDigest);
incoming.fill(0);
firstSnapshot.bytes.fill(0);
const secondSnapshot = value(api.blueprintSnapshot(checked));
assert.equal(secondSnapshot.snapshotDigest, firstSnapshot.snapshotDigest);
assert.deepEqual(Buffer.from(secondSnapshot.bytes), example('echo-blueprint.json'));
assert.ok(Object.isFrozen(secondSnapshot.value.capability_requirements));
for (const forged of [{...checked}, Object.create(Object.getPrototypeOf(checked)), new Proxy(checked, {})]) {
  assert.equal(api.blueprintSnapshot(forged).error.code, 'invalid_type');
}
const encoded = value(api.checkBlueprint(value(api.draftBlueprint(blueprint.value))));
assert.equal(value(api.blueprintSnapshot(encoded)).source, 'encoded_draft');
assert.equal(value(api.blueprintSnapshot(encoded)).snapshotDigest, secondSnapshot.snapshotDigest);

assert.equal(api.procedureNamespace(), 'io.github.baselabs/procedure');
const withoutSignatures = ({signatures, ...document}) => document;

const strictVectors = JSON.parse(readFileSync(join(root, 'test', 'support', 'strict_import_cases.json')));
const strictExpected = JSON.parse(readFileSync(join(root, 'test', 'support', 'strict_import_expected.json')));
const jcs = input => JSON.stringify(input, (_name, value) => {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    return Object.fromEntries(Object.entries(value).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0));
  }
  return value;
});
const strictDigest = (domain, bytes) => 'sha-256:' + createHash('sha256')
  .update('agent-blueprint-protocol/' + domain).update(Uint8Array.of(0)).update(bytes).digest('base64url');
const signatureTime = '2026-08-20T00:00:00Z';
const strictClock = Date.parse(signatureTime) + 1000;

function signedArtifact(input, side, signerScope, testByte) {
  const body = {...input};
  const digestField = side === 'blueprint' ? 'content_digest' : 'deployment_digest';
  delete body[digestField];
  const contentDigest = strictDigest(side + '-content', jcs(body));
  const kid = 'test-key';
  const protectedHeader = {alg: 'EdDSA', b64: false, crit: ['b64'], kid};
  const attributes = {algorithm: 'Ed25519', content_digest: contentDigest, created_at: signatureTime, key_id: kid, purpose: side};
  const fixtureKey = createPrivateKey({
    format: 'der', type: 'pkcs8', key: Buffer.concat([Buffer.from('302e020100300506032b657004220420', 'hex'), Buffer.alloc(32, testByte)]),
  });
  const key = createPublicKey(fixtureKey).export({format: 'der', type: 'spki'}).subarray(-32);
  const inputBytes = Buffer.from(Buffer.from(jcs(protectedHeader)).toString('base64url') + '.' + jcs(attributes));
  const signature = ed25519Sign(null, inputBytes, fixtureKey).toString('base64url');
  const value = {...body, [digestField]: contentDigest,
    signatures: [{protected: protectedHeader, signed_attributes: attributes, signature}]};
  const taggedFingerprint = strictDigest('signer-fingerprint', Buffer.concat([Buffer.from('Ed25519\0'), key]));
  const signers = {signerScope, keys: [{purpose: side, signerScope, keyId: kid, algorithm: 'ed25519', key}],
    required: [taggedFingerprint], additional: []};
  return {text: jcs(value), contentDigest, signers};
}

function strictFixture(revision, blueprintTransform = value => value, deploymentTransform = value => value) {
  const bpSource = blueprintTransform({...blueprint.value, protocol_revision: revision});
  const bp = signedArtifact(bpSource, 'blueprint', bpSource.producer.identity, 5);
  const {argument_schema, result_schema} = bpSource.capability_requirements[0];
  const link = strictDigest('binding-schema', jcs({argument_schema, result_schema}));
  const recoveryBuild = {kind: 'adapter', name: 'recovery-client', version: '1.0.0',
    digest: strictDigest('extension-schema', 'fixture adapter build')};
  const depSource = deploymentTransform({...deployment.value, protocol_revision: revision,
    build_identities: [recoveryBuild, ...deployment.value.build_identities],
    blueprint_release: {...deployment.value.blueprint_release, content_digest: bp.contentDigest},
    tool_bindings: deployment.value.tool_bindings.map(binding =>
      revision === 1 ? binding : {...binding, schema_digest: link})});
  const dep = signedArtifact(depSource, 'deployment', 'example.deployment', 6);
  const deploymentDigest = dep.contentDigest;
  const objectSchema = {type: 'object'};
  const bindingObservations = depSource.tool_bindings.map(binding => ({
    operation: binding.logical_operation, adapter: binding.adapter_identity, observedAt: strictClock,
    deploymentDigest, descriptorDigest: binding.descriptor_digest, argumentSchema: objectSchema, resultSchema: objectSchema,
  }));
  const interfaceDigest = strictDigest('extension-schema', '{}');
  const eligibility = Object.fromEntries([
    ['beneficiary', 'beneficiary'], ['owner', 'owner'], ['runtimePrincipal', 'runtime_principal'],
  ].map(([field, wire]) => {
    const kind = depSource.eligibility[wire].kind;
    return [field, [{kind, schema: objectSchema, predicate: {op: 'eq', path: ['body', 'kind'], value: kind}}]];
  }));
  const posture = {
    revisions: [revision], coreFields: value(api.blueprintMembers(1)), requiredCoreFields: [],
    requiredExtensions: [], extensions: {}, eligibility: {},
  };
  const policy = {
    name: 'strict-checks',
    blueprintSigners: bp.signers, deploymentSigners: dep.signers,
    release: {kind: 'exact', publisher: bp.signers.signerScope, blueprintId: bpSource.blueprint_id,
      releaseNumber: bpSource.release_number, contentDigest: bp.contentDigest},
    blueprintSupport: posture, deploymentSupport: {...posture, coreFields: value(api.deploymentMembers(1)), eligibility},
    requiredOperations: bindingObservations.map(row => row.operation), skippable: [],
    hostBounds: {...depSource.host_bounds, classification_ceiling: {ordinal: depSource.host_bounds.classification_ceiling, markers: []}},
    protectedClamp: 'acknowledge', maximumImpact: 'ordinary',
    timeLimits: {lifecycle: 1000, signature: 10000, attestation: 10000, observation: 1000},
    recoveryProfiles: {record_summary: interfaceDigest},
  };
  const entries = [['blueprint', bp], ['deployment', dep]];
  const lifecycle = {
    observedAt: strictClock, validUntil: strictClock + 1000,
    artifacts: entries.map(([side, a]) => ({side, signerScope: a.signers.signerScope, digest: a.contentDigest, state: 'active'})),
    keys: entries.map(([purpose, a]) => ({purpose, signerScope: a.signers.signerScope, fingerprint: a.signers.required[0],
      state: 'active', notBefore: strictClock - 2000, notAfter: strictClock + 10000})),
  };
  const installedBuilds = {deploymentDigest, observedAt: strictClock, builds: depSource.build_identities};
  const mutation = bindingObservations[1];
  const recovery = [{deploymentDigest, operation: mutation.operation, adapter: mutation.adapter,
    effectOwnerAdapter: depSource.effect_owner.adapter_identity, observedAt: strictClock,
    build: {...installedBuilds.builds[0]}, interfaceDigest, statusLookup: 'observed'}];

  return {bp: value(api.decodeCheckedBlueprint(bp.text)), dep: value(api.decodeCheckedDeployment(dep.text)),
    input: {policy, clock: strictClock, lifecycle, bindingObservations, installedBuilds,
      recovery, procedure: null, acknowledgments: []}};
}

function mutateStrict(input, change) {
  const policy = input.policy;
  const staleObservationTime = input.clock - policy.timeLimits.observation - 1;
  switch (change) {
    case 'none': break;
    case 'release_floor': Object.assign(policy.release, {kind: 'minimum', releaseNumber: 2, contentDigest: null}); break;
    case 'release_digest': policy.release.contentDigest = input.installedBuilds.deploymentDigest; break;
    case 'omit_observation': input.bindingObservations.shift(); break;
    case 'observation_adapter': input.bindingObservations[0].adapter = 'example.other'; break;
    case 'observation_future': input.bindingObservations[0].observedAt = input.clock + 1; break;
    case 'observation_digest': input.bindingObservations[0].deploymentDigest = policy.release.contentDigest; break;
    case 'required_binding': policy.requiredOperations = ['example.missing']; break;
    case 'recovery': input.recovery = []; break;
    case 'recovery_wrong_build': input.recovery[0].build = input.installedBuilds.builds[1]; break;
    case 'recovery_unpinned_build': input.recovery[0].build = {...input.recovery[0].build, version: '1.0.1'}; break;
    case 'recovery_wrong_adapter': input.recovery[0].effectOwnerAdapter = 'example.other'; break;
    case 'artifact_state': input.lifecycle.artifacts[1].state = 'retired'; break;
    case 'key_state': input.lifecycle.keys[1].state = 'revoked'; break;
    case 'core_support': policy.blueprintSupport.coreFields = []; break;
    case 'eligibility': policy.deploymentSupport.eligibility = {}; break;
    case 'build_observation_digest': input.installedBuilds.deploymentDigest = policy.release.contentDigest; break;
    case 'descriptor_first': {
      input.bindingObservations[0].descriptorDigest = policy.release.contentDigest;
      input.installedBuilds = null;
      break;
    }
    case 'unused_ack': {
      const check = ['installed_builds', 'deployment'];
      policy.skippable = [check];
      input.acknowledgments = [{check, reason: 'missing_observation'}];
      break;
    }
    case 'release_publisher': policy.release.publisher = 'example.other'; break;
    case 'release_blueprint': policy.release.blueprintId = 'example.other/unrelated'; break;
    case 'release_exact_number': policy.release.releaseNumber = 2; break;
    case 'no_required_signer': policy.blueprintSigners.required = []; break;
    case 'wrong_key_scope': policy.deploymentSigners.keys[0].signerScope = 'example.other'; break;
    case 'wrong_key_fingerprint': policy.deploymentSigners.required = policy.blueprintSigners.required; break;
    case 'duplicate_artifact_state': input.lifecycle.artifacts.push(input.lifecycle.artifacts[0]); break;
    case 'missing_artifact_state': input.lifecycle.artifacts.shift(); break;
    case 'stale_signature': input.policy.timeLimits.signature = 0; break;
    case 'stale_lifecycle_snapshot': input.lifecycle.observedAt = input.clock - policy.timeLimits.lifecycle - 1; break;
    case 'duplicate_key_state': input.lifecycle.keys.push(input.lifecycle.keys[0]); break;
    case 'missing_key_state': input.lifecycle.keys.pop(); break;
    case 'expired_key_state': input.lifecycle.keys[1].notAfter = input.clock - 1; break;
    case 'observation_stale': input.bindingObservations[0].observedAt = staleObservationTime; break;
    case 'duplicate_observation': input.bindingObservations.push(input.bindingObservations[0]); break;
    case 'missing_installed_builds': input.installedBuilds = null; break;
    case 'stale_installed_builds': input.installedBuilds.observedAt = staleObservationTime; break;
    case 'duplicate_installed_build': input.installedBuilds.builds.push(input.installedBuilds.builds[0]); break;
    case 'indeterminate_recovery': input.recovery[0].statusLookup = 'indeterminate'; break;
    case 'stale_recovery': input.recovery[0].observedAt = staleObservationTime; break;
    case 'extra_installed_build': input.installedBuilds.builds.push({...input.installedBuilds.builds[0], name: 'example.extra'}); break;
    case 'missing_installed_build': input.installedBuilds.builds.shift(); break;
    case 'wrong_installed_build_digest': input.installedBuilds.builds[0].digest = policy.release.contentDigest; break;
    case 'missing_descriptor': input.bindingObservations[0].descriptorDigest = null; break;
    case 'missing_schema':
      Object.assign(input.bindingObservations[0], {argumentSchema: null, resultSchema: null});
      break;
    case 'observed_schema_mismatch': input.bindingObservations[0].resultSchema = {type: 'array'}; break;
    case 'missing_ack':
      mutateStrict(input, 'unused_ack');
      input.installedBuilds = null;
      input.acknowledgments = [];
      break;
    case 'wrong_ack_subject':
      mutateStrict(input, 'missing_ack');
      input.acknowledgments = [{check: ['descriptor_observation', 'example.demo.read_shape'], reason: 'missing_observation'}];
      break;
    case 'duplicate_ack':
      mutateStrict(input, 'unused_ack');
      input.acknowledgments.push(input.acknowledgments[0]);
      break;
    case 'wildcard_skip': policy.skippable = [['descriptor_observation', 'example.*']]; break;
    case 'lifecycle_before_release':
      mutateStrict(mutateStrict(input, 'release_digest'), 'artifact_state');
      break;
    case 'release_before_core':
      mutateStrict(mutateStrict(input, 'core_support'), 'release_digest');
      break;
    case 'duplicate_signer_key':
      policy.blueprintSigners.keys.push(policy.blueprintSigners.keys[0]);
      break;
    case 'malformed_signer_key': policy.blueprintSigners.keys[0].key = Buffer.alloc(1); break;
    case 'policy_before_signer_key':
      mutateStrict(input, 'duplicate_signer_key');
      policy.name = '';
      break;
    case 'large_inputs_valid_shape': {
      const first = input.bindingObservations[0];
      const argumentSchema = {const: 'a'.repeat(95000)};
      input.bindingObservations = Array.from({length: 54}, (_, index) => ({
        ...first, operation: 'example.operation' + (index + 1), argumentSchema,
      }));
      break;
    }
    case 'large_inputs_bad_ack':
      mutateStrict(input, 'large_inputs_valid_shape');
      input.acknowledgments = [{check: ['installed_builds', 'deployment'], reason: 'encoded_draft'}];
      break;
    default: assert.fail(change);
  }
  return input;
}

for (const revision of [1, 2]) {
  const prefix = strictFixture(revision, source => source, source => ({
    ...source, build_identities: [...source.build_identities, ...['tool kit', 'tool'].map(name => ({
      ...source.build_identities[1], name,
    }))],
  }));
  const prefixImport = value(api.strictImport(prefix.bp, prefix.dep, prefix.input));
  assert.equal(value(api.importScope(prefixImport)).inputDigest,
    strictExpected[revision].build_name_prefix_input_digest, 'build name prefix ordering');

  for (const vector of strictVectors.filter(row => row.entry === undefined)) {
    const {bp, dep, input} = strictFixture(revision);
    if (vector.change === 'permissive_evidence' || vector.change === 'checked_as_permissive') {
      const checked = value(api.strictImport(bp, dep, input));
      const result = vector.change === 'permissive_evidence'
        ? api.importEvidence(permissiveEvidence, value(api.importScope(checked)))
        : api.canonicalBytes(checked);
      assert.deepEqual(result, {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
      continue;
    }
    if (vector.change === 'blueprint_signature') {
      const {signatures} = value(api.blueprintSnapshot(bp)).value;
      const deployment = value(api.deploymentSnapshot(dep)).value;
      const result = api.decodeCheckedDeployment(jcs({...deployment, signatures}));
      assert.deepEqual(result, {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
      continue;
    }
    const result = vector.change === 'unsigned_pair'
      ? api.strictImport(
        value(api.decodeCheckedBlueprint(jcs(withoutSignatures(value(api.blueprintSnapshot(bp)).value)))),
        value(api.decodeCheckedDeployment(jcs(withoutSignatures(value(api.deploymentSnapshot(dep)).value)))),
        input,
      )
      : api.strictImport(bp, dep, mutateStrict(input, vector.change));
    if (vector.change === 'none') {
      const checked = value(result);
      const scope = value(api.importScope(checked));
      const wireIdentity = ({source, contentDigest, snapshotDigest}) =>
        ({source, content_digest: contentDigest, snapshot_digest: snapshotDigest});
      assert.deepEqual({blueprint: wireIdentity(scope.blueprint), deployment: wireIdentity(scope.deployment),
        policy_digest: scope.policyDigest, input_digest: scope.inputDigest}, strictExpected[revision].scope);
      const evidence = value(api.importEvidence(checked, scope));
      assert.deepEqual(value(api.verifyCheckedBinding(dep, bp, {
        requiredOperations: input.policy.requiredOperations,
        clock: input.clock,
        timeLimits: input.policy.timeLimits,
        recoveryProfiles: input.policy.recoveryProfiles,
        observations: input.bindingObservations,
        installedBuilds: input.installedBuilds,
        recovery: input.recovery,
      })), evidence.binding);
      assert.deepEqual(evidence.signatures.map(s => s.signerScope), ['example.demo', 'example.deployment']);
      assert.ok(evidence.binding.operations.every(row => row.selected));
      assert.deepEqual(evidence.binding.installedBuilds, input.installedBuilds.builds);

      for (const forged of [{...checked}, Object.create(Object.getPrototypeOf(checked)), new Proxy(checked, {})]) {
        assert.deepEqual(api.importEvidence(forged, scope).error, {code: 'digest_mismatch', subject: ['scope']});
      }
      const bytes = value(api.deploymentSnapshot(dep)).bytes;
      bytes.fill(0);
      assert.deepEqual(value(api.importEvidence(checked, scope)), evidence);

      const context = {scope, clock: input.clock, lifecycle: input.lifecycle};
      const makeCall = operation => ({
        phase: 'before_send', id: 'example.call', blueprintDigest: scope.blueprint.contentDigest,
        deploymentDigest: scope.deployment.contentDigest, operation: operation.operation, kind: operation.kind,
        adapter: operation.adapter, descriptorDigest: operation.descriptorDigest, schemaDigest: operation.schemaDigest,
        impact: 'ordinary', maximumImpact: 'ordinary', classification: {ordinal: 'internal', markers: []},
        classificationCeiling: {ordinal: 'internal', markers: []}, disclosureCeiling: 'summary',
        argumentBytes: Buffer.from('{}'), resultBytes: null, resultClassification: null, expectedCommitment: null,
        attempt: null, executionBoundary: null, effectOwnerAdapter: operation.recovery?.effectOwnerAdapter ?? null,
        recoveryInterfaceDigest: operation.recovery?.interfaceDigest ?? null,
      });
      const [read, mutation] = evidence.binding.operations;
      assert.equal(mutation.recovery.effectOwnerCheck, 'matched');
      assert.equal(mutation.recovery.buildCheck, 'matched');
      assert.equal(mutation.recovery.effectOwnerAdapter, input.recovery[0].effectOwnerAdapter);
      assert.deepEqual(mutation.recovery.build, input.recovery[0].build);
      const call = makeCall(read);
      const sent = value(api.checkCall(checked, context, call));
      const expected = strictExpected[revision];
      assert.equal(sent.commitment, expected.commitment);
      assert.equal(sent.argumentDigest, expected.argument_digest);
      assert.deepEqual(sent.limitations, expected.capability_call_limitations);
      const returned = {...call, phase: 'returned', resultBytes: Buffer.from('{"ok":true}'),
        resultClassification: call.classification, expectedCommitment: sent.commitment};
      const checkedResult = value(api.checkCall(checked, context, returned));
      assert.ok(checkedResult.resultDigest);
      assert.equal(checkedResult.argumentDigest, sent.argumentDigest);

      const largeBytes = Buffer.from('{"data":"' + 'a'.repeat(79989) + '"}');
      assert.equal(largeBytes.length, 80000);
      const large = value(api.checkCall(checked, context, {...call, argumentBytes: largeBytes}));
      assert.equal(large.argumentDigest, expected.large_argument.argument_digest);
      assert.equal(large.commitment, expected.large_argument.commitment);
      const largeReturned = value(api.checkCall(checked, context, {
        ...returned, argumentBytes: largeBytes, expectedCommitment: large.commitment,
      }));
      assert.equal(largeReturned.argumentDigest, large.argumentDigest);
      assert.equal(largeReturned.commitment, large.commitment);

      const preimage = Buffer.from(jcs(expected.commitment_preimage));
      assert.equal(strictDigest('call-input', preimage), sent.commitment);
      const checkedPreimage = value(api.checkCall(checked, context, {...call, argumentBytes: preimage}));
      assert.equal(checkedPreimage.argumentDigest, expected.preimage_argument_digest);
      assert.notEqual(checkedPreimage.argumentDigest, sent.commitment);

      const oversize = Buffer.alloc(5000001, 0x20);
      const callCandidates = {
        call_operation: {...call, operation: 'example.missing'},
        call_effect_only: makeCall(mutation),
        call_kind: {...call, kind: 'mutation'},
        call_blueprint_digest: {...call, blueprintDigest: scope.deployment.contentDigest},
        call_deployment_digest: {...call, deploymentDigest: scope.blueprint.contentDigest},
        call_schema_digest: {...call, schemaDigest: scope.inputDigest},
        call_descriptor_digest: {...call, descriptorDigest: scope.inputDigest},
        call_adapter: {...call, adapter: 'example.other'},
        call_read_recovery: {...call, effectOwnerAdapter: 'example.other'},
        call_attempt: {...call, attempt: scope.inputDigest},
        call_returned_id: {...returned, id: 'example.other'},
        call_returned_commitment: {...returned, expectedCommitment: scope.inputDigest},
        call_oversize_unknown: {...call, operation: 'example.missing', argumentBytes: oversize},
        call_oversize_argument: {...call, argumentBytes: oversize},
        call_oversize_wrong_commitment: {...returned, resultBytes: oversize, expectedCommitment: scope.inputDigest},
        call_oversize_result: {...returned, resultBytes: oversize},
      };
      for (const vector of strictVectors.filter(row => row.entry === 'call' && (row.revision ?? revision) === revision)) {
        assert.deepEqual(api.checkCall(checked, context, callCandidates[vector.change]),
          {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
      }
      assert.equal(api.checkCall(checked, context, {...returned, argumentBytes: Buffer.from('{"other":true}')}).error.code, 'digest_mismatch');
      assert.equal(api.checkCall(checked, context, {...call, argumentBytes: Buffer.from('[]')}).error.subject[0], 'arguments');
      assert.equal(api.checkCall(checked, context, {...returned, resultBytes: Buffer.from('[]')}).error.subject[0], 'result');
      assert.equal(api.checkCall(checked, {...context, clock: context.clock - 1}, call).error.code, 'lifecycle_state_invalid');

      const later = context.clock + 1001;
      const freshLifecycle = {...context.lifecycle, observedAt: later, validUntil: later + 1000};
      assert.deepEqual(api.checkCall(checked, {...context, clock: later, lifecycle: freshLifecycle}, call).error,
        {code: 'binding_attestation_stale', subject: ['observations', read.operation, 'observed_at']});

      const allDimensions = {attempts: 2, concurrency: 1, children: 3, descendants: 63, depth: 7, elapsedMs: 0};
      const maximumStep = {kind: 'child_attempt', elapsedMs: 60000};
      const exact = value(api.checkRunLimits(checked, context, allDimensions, maximumStep));
      assert.deepEqual(exact.projected, exact.limits);
      for (const vector of strictVectors.filter(row => row.entry === 'run')) {
        const field = vector.change === 'elapsed_ms' ? 'elapsedMs' : vector.change;
        const usage = field === 'step_elapsed_ms' ? allDimensions : {...allDimensions, [field]: vector.value};
        const next = field === 'step_elapsed_ms' ? {...maximumStep, elapsedMs: vector.value} : maximumStep;
        assert.deepEqual(api.checkRunLimits(checked, context, usage, next),
          {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
      }

      const step = {kind: 'attempt', elapsedMs: 1};
      const usage = {attempts: 2, concurrency: 1, children: 0, descendants: 0, depth: 0, elapsedMs: 0};
      assert.equal(value(api.checkRunLimits(checked, context, usage, step)).projected.attempts, 3);

      const model = {modelRole: 'reasoner', maxTokens: 50000, maxCost: {amount: 500, currency: 'USD'}};
      const modelCandidates = vector => ({
        unchanged: model,
        model_role: {...model, modelRole: vector.value},
        max_tokens: {...model, maxTokens: vector.value},
        amount: {...model, maxCost: {...model.maxCost, amount: vector.value}},
        currency: {...model, maxCost: {...model.maxCost, currency: vector.value}},
      });
      for (const vector of strictVectors.filter(row => row.entry === 'model' && row.revision === revision)) {
        assert.deepEqual(api.checkModelCall(checked, context, modelCandidates(vector)[vector.change]),
          {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
      }
      if (revision === 2) {
        assert.deepEqual(value(api.checkCall(checked, context, makeCall(mutation))).limitations, []);
        assert.deepEqual(value(api.checkModelCall(checked, context, model)), value(api.checkModelCall(checked, context, model)));
        const minimum = {...model, maxTokens: 1, maxCost: {...model.maxCost, amount: 0}};
        assert.deepEqual(value(api.checkModelCall(checked, context, minimum)).declared, minimum);
      }
    } else {
      assert.deepEqual(result, {ok: false, error: {code: vector.code, subject: vector.subject}}, vector.name);
    }
  }

  const {bp, dep, input} = strictFixture(revision);
  if (revision === 2) {
    const observation = input.installedBuilds;
    const options = {observation, clock: input.clock, maximumAge: input.policy.timeLimits.observation};
    assert.deepEqual(value(api.verifyCheckedCompatibility(dep, options)), {
      deploymentDigest: observation.deploymentDigest,
      identities: observation.builds,
    });
    assert.deepEqual(api.verifyCheckedCompatibility(dep, {
      ...options, clock: observation.observedAt + options.maximumAge + 1,
    }), {ok: false, error: {code: 'binding_attestation_stale', subject: ['installed_builds', 'observed_at']}});
    const [read, mutation] = input.bindingObservations;
    const mismatched = {...input, bindingObservations: [read, {...mutation, resultSchema: {type: 'array'}}]};
    assert.deepEqual(api.strictImport(bp, dep, mismatched).error,
      {code: 'digest_mismatch', subject: ['observations','record_summary','schema_digest']});
  }
  let reads = 0;
  Object.defineProperty(input.bindingObservations[0], 'adapter', {enumerable: true, get() {
    reads++;
    return reads === 1 ? 'example.adapters.tools' : 'example.other';
  }});
  assert.equal(api.strictImport(bp, dep, input).error.code, 'invalid_type');
  assert.equal(reads, 0);
}

{
  const {bp, dep, input} = strictFixture(2, source => ({...source,
    capability_requirements: source.capability_requirements.map(capability => ({...capability, impact_class: 'money'})),
  }));
  assert.deepEqual(api.strictImport(bp, dep, input).error,
    {code: 'invalid_constraint', subject: ['policy','maximum_impact','example.demo.read_shape']});
  input.policy.maximumImpact = 'money';
  const checked = value(api.strictImport(bp, dep, input));
  const scope = value(api.importScope(checked));
  const {binding} = value(api.importEvidence(checked, scope));
  const [operation] = binding.operations;
  const ctx = {scope, clock: input.clock, lifecycle: input.lifecycle};
  const call = {
    phase: 'before_send', id: 'example.call', blueprintDigest: scope.blueprint.contentDigest,
    deploymentDigest: scope.deployment.contentDigest, operation: operation.operation, kind: operation.kind,
    adapter: operation.adapter, descriptorDigest: operation.descriptorDigest, schemaDigest: operation.schemaDigest,
    impact: 'money', maximumImpact: 'ordinary', classification: {ordinal: 'internal', markers: []},
    classificationCeiling: {ordinal: 'internal', markers: []}, disclosureCeiling: 'summary',
    argumentBytes: Buffer.from('{}'), resultBytes: null, resultClassification: null, expectedCommitment: null,
    attempt: null, executionBoundary: null, effectOwnerAdapter: null, recoveryInterfaceDigest: null,
  };
  assert.deepEqual(api.checkCall(checked, ctx, call).error,
    {code: 'invalid_constraint', subject: ['call','impact']});
  const checkedCall = {...call, maximumImpact: 'money'};
  assert.equal(value(api.checkCall(checked, ctx, checkedCall)).bounds.effect_impact_ceiling, 'money');
  const classified = {...checkedCall, classification: {ordinal: 'confidential', markers: ['phi']}};
  assert.deepEqual(api.checkCall(checked, ctx, classified).error,
    {code: 'invalid_constraint', subject: ['arguments','classification']});
}

{
  const namespace = 'example.demo/check';
  const {bp, dep, input} = strictFixture(2, source => ({...source,
    extensions: {...source.extensions, critical: {[namespace]: {ready: true}}},
  }));
  const subject = ['blueprint','extensions','critical',namespace];
  assert.deepEqual(api.strictImport(bp, dep, input).error, {code: 'extension_unknown_critical', subject});
  const schema = {type: 'object'};
  const schemaDigest = strictDigest('extension-schema', jcs(schema));
  const registration = {namespace, owner: 'example.demo', criticality: 'critical', state: 'deprecated',
    schemaDigest, a2aUri: null, promotedAtRevision: null};
  const rule = {registration, schema, predicate: null};
  input.policy.blueprintSupport.extensions[namespace] = rule;
  assert.deepEqual(api.strictImport(bp, dep, input).error, {code: 'extension_unknown_critical', subject});
  rule.predicate = {op: 'eq', path: ['body','ready'], value: false};
  assert.deepEqual(api.strictImport(bp, dep, input).error,
    {code: 'invalid_constraint', subject: [...subject,'semantic_rule']});
  rule.predicate.value = true;
  const checked = value(api.strictImport(bp, dep, input));
  const scope = value(api.importScope(checked));
  const [artifact] = value(api.importEvidence(checked, scope)).negotiation;
  assert.deepEqual(artifact.extensions, [{side: 'blueprint', namespace, disposition: 'checked',
    lifecycle: 'deprecated', schemaDigest, semanticRule: strictDigest('import-policy', jcs({
      registration: {namespace, owner: 'example.demo', criticality: 'critical', state: 'deprecated',
        schema_digest: schemaDigest, a2a_uri: null, promoted_at_revision: null},
      schema, predicate: rule.predicate,
    })), notices: ['extension_deprecated']}]);
}

{
  const procedureCase = procedures.find(row => row.id === 'procedure-valid');
  const original = procedureCase.input.inputs;
  const checked = value(api.decodeCheckedDeployment(procedureCase.input.text));
  const inventory = {
    manifestDigest: original.inventory.manifest_digest, attempt: original.inventory.attempt,
    executionBoundary: original.execution_boundary, phase: 'before_send',
    builds: original.inventory.builds, instances: original.inventory.instances,
  };
  const inputs = {inventory, attempt: original.attempt, executionBoundary: original.execution_boundary,
    phase: 'before_send', acceptedProfiles: original.accepted_profiles,
    children: original.children, documents: original.documents};
  const commitment = value(api.procedureInventoryCommitment(inventory));
  assert.equal(commitment, strictDigest('procedure-inventory', jcs({
    ...original.inventory, execution_boundary: original.execution_boundary, phase: 'before_send',
  })));
  assert.equal(value(api.verifyCheckedProcedure(checked, inputs)).commitment, commitment);
  assert.deepEqual(api.verifyCheckedProcedure(checked, {...inputs, phase: 'returned'}).error,
    {code: 'binding_incomplete', subject: ['inventory','phase']});
  assert.deepEqual(api.verifyCheckedProcedure(checked, {...inputs, executionBoundary: inputs.attempt}).error,
    {code: 'binding_incomplete', subject: ['inventory','execution_boundary']});
  const returnedInventory = {...inventory, phase: 'returned'};
  const returnedCommitment = value(api.procedureInventoryCommitment(returnedInventory));
  assert.notEqual(returnedCommitment, commitment);
  assert.equal(value(api.verifyCheckedProcedure(checked, {...inputs, phase: 'returned', inventory: returnedInventory})).commitment,
    returnedCommitment);
}

console.log('consumer: every facade, corpus, malformed inputs, and deep-import denial passed');
