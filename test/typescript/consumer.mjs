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

function signedArtifact(input, side, signerScope, testByte, createdAt = signatureTime) {
  const body = {...input};
  const digestField = side === 'blueprint' ? 'content_digest' : 'deployment_digest';
  delete body[digestField];
  const contentDigest = strictDigest(side + '-content', jcs(body));
  const kid = 'test-key';
  const protectedHeader = {alg: 'EdDSA', b64: false, crit: ['b64'], kid};
  const attributes = {algorithm: 'Ed25519', content_digest: contentDigest, created_at: createdAt, key_id: kid, purpose: side};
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

function strictFixture(revision, blueprintTransform = value => value, deploymentTransform = value => value, createdAt) {
  const bpSource = blueprintTransform({...blueprint.value, protocol_revision: revision});
  const bp = signedArtifact(bpSource, 'blueprint', bpSource.producer.identity, 5, createdAt);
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

const procedureNamespace = 'io.github.baselabs/procedure';

function procedurePair() {
  const original = procedures.find(row => row.id === 'procedure-valid').input;
  const body = JSON.parse(original.text).extensions.critical[procedureNamespace];
  const {bp, dep, input} = strictFixture(2, source => source, source => ({
    ...source, extensions: {...source.extensions, critical: {[procedureNamespace]: body}},
  }));
  const raw = original.inputs;
  const inventory = {
    manifestDigest: input.installedBuilds.deploymentDigest, attempt: raw.inventory.attempt,
    executionBoundary: raw.execution_boundary, phase: 'before_send',
    builds: input.installedBuilds.builds, instances: raw.inventory.instances,
  };
  input.procedure = {inventory, attempt: inventory.attempt, executionBoundary: inventory.executionBoundary,
    phase: inventory.phase, acceptedProfiles: raw.accepted_profiles, children: raw.children, documents: {}};
  const {schema_digest, a2a_uri, promoted_at_revision, ...entry} =
    JSON.parse(readFileSync(join(root, 'spec', 'registry', 'registry.json'))).entries
      .find(row => row.namespace === procedureNamespace);
  input.policy.deploymentSupport.extensions[procedureNamespace] = {
    schema: value(api.procedureSchema()), predicate: null,
    registration: {...entry, schemaDigest: schema_digest, a2aUri: a2a_uri, promotedAtRevision: promoted_at_revision},
  };
  return {bp, dep, input};
}

function patchArtifact(source, patch) {
  if (!patch) return source;
  const copy = structuredClone(source);
  const parent = patch.path.slice(0, -1).reduce((current, key) => current[key], copy);
  parent[patch.path.at(-1)] = patch.value;
  return copy;
}

function encodedBlueprint(bp) {
  return value(api.checkBlueprint(value(api.draftBlueprint(value(api.blueprintSnapshot(bp)).value))));
}

function callFor(scope, operation) {
  const classification = {ordinal: 'internal', markers: []};
  return {
    phase: 'before_send', id: 'example.call', blueprintDigest: scope.blueprint.contentDigest,
    deploymentDigest: scope.deployment.contentDigest, operation: operation.operation, kind: operation.kind,
    adapter: operation.adapter, descriptorDigest: operation.descriptorDigest, schemaDigest: operation.schemaDigest,
    impact: 'ordinary', maximumImpact: 'ordinary', classification, classificationCeiling: classification,
    disclosureCeiling: 'summary', argumentBytes: Buffer.from('{}'), resultBytes: null,
    resultClassification: null, expectedCommitment: null, attempt: null, executionBoundary: null,
    effectOwnerAdapter: operation.recovery?.effectOwnerAdapter ?? null,
    recoveryInterfaceDigest: operation.recovery?.interfaceDigest ?? null,
  };
}

function callContextVector(change, bp, dep, input) {
  const [initialRead, initialMutation] = input.bindingObservations;
  switch (change) {
    case 'invalid_result_schema': initialRead.resultSchema = {type: 'nonesuch'}; break;
    case 'stale_recovery': input.recovery[0].observedAt = input.clock - 1; break;
    case 'stale_builds': input.installedBuilds.observedAt = input.clock - 1; break;
    case 'omitted_builds_call': {
      const check = ['installed_builds', 'deployment'];
      input.installedBuilds = null;
      input.policy.skippable = [check];
      input.acknowledgments = [{check, reason: 'missing_observation'}];
      break;
    }
    case 'selected_operation_missing_observation': {
      const skips = ['descriptor_observation','schema_observation','observation_freshness']
        .map(kind => [kind, initialRead.operation]);
      input.bindingObservations = [initialMutation];
      input.policy.skippable = skips;
      input.acknowledgments = skips.map(check => ({check, reason: 'missing_observation'}));
      break;
    }
  }
  const imported = api.strictImport(bp, dep, input);
  if (change === 'invalid_result_schema') return imported;
  const checked = value(imported);
  const scope = value(api.importScope(checked));
  const {binding: {operations: [read, mutation], installedBuilds}} = value(api.importEvidence(checked, scope));
  const context = {scope, clock: input.clock, lifecycle: {...input.lifecycle}};
  let operation = read;
  switch (change) {
    case 'clock_regression': context.clock--; break;
    case 'snapshot_regression': context.lifecycle.observedAt--; break;
    case 'stale_operation':
    case 'stale_run_operation':
      context.clock += 1001;
      context.lifecycle.observedAt = context.clock;
      context.lifecycle.validUntil = context.clock;
      break;
    case 'stale_recovery': operation = mutation;
    case 'stale_builds': context.clock += 1000; break;
  }
  const call = callFor(scope, operation);
  switch (change) {
    case 'bad_call_context': return api.checkCall(checked, null, call);
    case 'bad_context_lifecycle': return api.checkCall(checked, {...context, lifecycle: null}, call);
    case 'extra_call_field': return api.checkCall(checked, context, {...call, extra: true});
    case 'malformed_call_digest': return api.checkCall(checked, context, {...call, schemaDigest: null});
    case 'malformed_call_phase': return api.checkCall(checked, context, {...call, phase: 'other'});
    case 'malformed_call_classification': return api.checkCall(checked, context, {...call, classification: null});
    case 'stale_run_operation':
      return api.checkRunLimits(checked, context, {
        attempts: 0, concurrency: 0, children: 0, descendants: 0, depth: 0, elapsedMs: 0,
      }, {kind: 'attempt', elapsedMs: 1});
    case 'malformed_model_cost':
      return api.checkModelCall(checked, context, {modelRole: 'reasoner', maxTokens: 1, maxCost: null});
    case 'procedure_call': {
      const {attempt, executionBoundary} = input.procedure;
      const matching = {...call, attempt, executionBoundary};
      const checkedCall = value(api.checkCall(checked, context, matching));
      assert.equal(checkedCall.phase, 'before_send');
      assert.equal(checkedCall.operation, 'example.demo.read_shape');
      assert.equal(checkedCall.resultDigest, null);
      return api.checkCall(checked, context, {...matching, attempt: executionBoundary});
    }
    case 'omitted_builds_call': {
      assert.equal(installedBuilds, null);
      const result = api.checkCall(checked, context, call);
      const checkedCall = value(result);
      assert.equal(checkedCall.phase, 'before_send');
      assert.equal(checkedCall.operation, 'example.demo.read_shape');
      assert.equal(checkedCall.resultDigest, null);
      return result;
    }
    default: return api.checkCall(checked, context, call);
  }
}

function optionalExtensionVector(vector, bp, dep, input) {
  const {namespace} = vector;
  if (vector.change === 'unacknowledged_extension') return api.strictImport(bp, dep, input);
  const support = input.policy.blueprintSupport;
  if (vector.required) support.requiredExtensions = [namespace];
  const schema = {type: 'object'};
  const schemaDigest = strictDigest('extension-schema', jcs(schema));
  const criticality = vector.critical ? 'critical' : 'optional';
  const state = vector.retired ? 'retired' : 'active';
  const promotedAtRevision = vector.promotion ?? null;
  const predicate = vector.predicate ?? null;
  if (vector.registered) {
    support.extensions[namespace] = {
      registration: {namespace, owner: 'example.demo', criticality, state, schemaDigest, a2aUri: null, promotedAtRevision},
      schema: vector.schema ? schema : null, predicate,
    };
  }
  const result = api.negotiateChecked(bp, support);
  if (result.ok) {
    const semanticRule = vector.disposition === 'checked'
      ? strictDigest('import-policy', jcs({
        registration: {namespace, owner: 'example.demo', criticality, state, schema_digest: schemaDigest,
          a2a_uri: null, promoted_at_revision: promotedAtRevision},
        schema, predicate,
      }))
      : null;
    assert.deepEqual(result.value.extensions, [{
      side: 'blueprint', namespace, lifecycle: vector.lifecycle, notices: vector.notices,
      disposition: vector.disposition, schemaDigest: semanticRule === null ? null : schemaDigest, semanticRule,
    }]);
  }
  return result;
}

function standaloneVector(vector) {
  const {entry, change} = vector;
  if (entry === 'report') {
    const [first, ...rest] = run;
    return api.buildReport(corpus, change === 'report_groups' ? [null, ...rest] : [[null, ...first.slice(1)], ...rest]);
  }
  if (entry === 'schema') {
    const result = api.validateSchemaInstance({$defs: {target: {type: 'string'}}, $ref: vector.value}, 'matched');
    assert.equal(value(result), true);
    return result;
  }
  const {bp, dep, input} = change.startsWith('procedure_') || entry === 'procedure' || entry === 'inventory'
    ? procedurePair()
    : strictFixture(2, source => {
      if (entry === 'omission' && vector.namespace) {
        source.extensions = {...source.extensions, optional: {[vector.namespace]: {}}};
      }
      if (['optional_extension', 'unacknowledged_extension'].includes(change)) {
        source.extensions = {...source.extensions, optional: {[vector.namespace]: {enabled: true}}};
      }
      if (change === 'unknown_critical_extension') {
        source.extensions = {...source.extensions, critical: {[vector.namespace]: {}}};
      }
      return patchArtifact(source, vector.blueprintPatch);
    }, source => patchArtifact(source, vector.deploymentPatch ?? vector.patch), vector.created);
  const depSupport = input.policy.deploymentSupport;
  const support = vector.side === 'deployment' ? depSupport : input.policy.blueprintSupport;
  const procedure = input.procedure;
  const rule = depSupport.extensions[procedureNamespace];
  const [read, mutation] = input.bindingObservations;
  const bindings = {
    requiredOperations: input.policy.requiredOperations, clock: input.clock, timeLimits: input.policy.timeLimits,
    recoveryProfiles: input.policy.recoveryProfiles, observations: input.bindingObservations,
    installedBuilds: input.installedBuilds, recovery: input.recovery,
  };
  if (entry === 'artifact' || entry === 'parity') {
    const blueprint = vector.side === 'blueprint';
    const decode = blueprint ? api.decodeCheckedBlueprint : api.decodeCheckedDeployment;
    const snapshot = value(blueprint ? api.blueprintSnapshot(bp) : api.deploymentSnapshot(dep));
    if (vector.replace) {
      const [before, after] = vector.replace;
      const text = Buffer.from(snapshot.bytes).toString();
      assert.ok(text.includes(before), vector.name);
      return decode(text.replace(before, () => after));
    }
    if (change === 'stale_draft_digest') {
      const draft = api.draftBlueprint(patchArtifact(snapshot.value, vector));
      return draft.ok ? api.checkBlueprint(draft.value) : draft;
    }
    let reads = 0;
    const noRead = () => { reads++; return undefined; };
    let options = {bounds: vector.bounds};
    if (change.endsWith('_bounds_getter')) options = Object.defineProperty({}, 'bounds', {enumerable: true, get: noRead});
    if (change.endsWith('_options_proxy')) options = new Proxy({}, {get: noRead, ownKeys: noRead, getPrototypeOf: noRead});
    const result = decode(snapshot.bytes, options);
    assert.equal(reads, 0, 'Options must be read as data');
    return result;
  }
  if (entry === 'call_context') return callContextVector(change, bp, dep, input);
  if (entry === 'inventory') return api.procedureInventoryCommitment({...procedure.inventory, extra: true});
  if (entry === 'lifecycle') {
    if (change === 'malformed_artifact_state') input.lifecycle.artifacts = [null];
    if (change === 'malformed_key_state') input.lifecycle.keys = [null];
    if (change === 'malformed_signer_pins') input.policy.blueprintSigners = null;
    if (change === 'malformed_release_rule') input.policy.release = null;
    if (change === 'malformed_ack_list') input.acknowledgments = null;
    if (change === 'malformed_ack_row') input.acknowledgments = [null];
    if (change === 'malformed_skip_key') input.policy.skippable = [null];
    if (change === 'malformed_procedure_inputs') input.procedure = [];
    if (change === 'future_lifecycle_observation') input.lifecycle.observedAt = input.clock + vector.value;
    if (change === 'expired_snapshot') {
      input.lifecycle.observedAt = input.clock - 2;
      input.lifecycle.validUntil = input.clock + vector.value;
    }
    if (change === 'key_not_valid_at_creation') input.lifecycle.keys[0].notBefore = input.clock;
    return api.strictImport(bp, dep, input);
  }
  if (entry === 'replay') {
    const original = value(api.strictImport(bp, dep, input));
    const scope = value(api.importScope(original));
    if (change === 'changed_byte_source') {
      return api.importEvidence(original, {...scope, blueprint: {...scope.blueprint, source: 'encoded_draft'}});
    }
    if (change === 'changed_policy') input.policy.maximumImpact = 'money';
    if (change === 'changed_observations') read.observedAt--;
    const alternate = value(api.strictImport(bp, dep, input));
    return api.importEvidence(alternate, scope);
  }
  if (entry === 'omission') {
    if (change === 'unacknowledged_draft' || change === 'allowed_unacknowledged_draft') {
      if (change === 'allowed_unacknowledged_draft') input.policy.skippable = [['received_bytes', 'blueprint']];
      return api.strictImport(encodedBlueprint(bp), dep, input);
    }
    const {namespace, state, reason} = vector;
    const check = ['optional_extension', 'blueprint', namespace];
    input.policy.skippable = [check];
    input.acknowledgments = [{check, reason}];
    if (state === 'reserved') {
      support.extensions = {[namespace]: {registration: {namespace, owner: 'example.demo', criticality: 'optional',
        state, schemaDigest: null, a2aUri: null, promotedAtRevision: null}, schema: null, predicate: null}};
    }
    const imported = api.strictImport(bp, dep, input);
    if (imported.ok) {
      const {negotiation: [{extensions: [fact]}]} = value(api.importEvidence(imported.value, value(api.importScope(imported.value))));
      assert.equal(fact.disposition, reason === 'payload_retained' ? 'retained' : 'quarantined');
    }
    return imported;
  }
  switch (change) {
    case 'unknown_critical_extension': break;
    case 'optional_extension':
    case 'unacknowledged_extension': return optionalExtensionVector(vector, bp, dep, input);
    case 'malformed_core_names': support.coreFields = vector.value; break;
    case 'malformed_extension_row': support.extensions = {'example.demo.extra': null}; break;
    case 'bad_extension_promotion':
    case 'compiled_criticality_conflict': {
      const registration = {...procedurePair().input.policy.deploymentSupport.extensions[procedureNamespace].registration};
      if (change === 'bad_extension_promotion') registration.promotedAtRevision = vector.value;
      else registration.criticality = 'optional';
      support.extensions = {[procedureNamespace]: {registration, schema: null, predicate: null}};
      break;
    }
    case 'malformed_eligibility_list': support.eligibility.beneficiary = vector.value; break;
    case 'malformed_eligibility_row': support.eligibility.beneficiary = [vector.value]; break;
    case 'eligibility_predicate': support.eligibility.beneficiary[0].predicate = vector.predicate; break;
    case 'unsigned_deployment': {
      const {value: document} = value(api.deploymentSnapshot(dep));
      const unsigned = value(api.decodeCheckedDeployment(jcs(withoutSignatures(document))));
      return api.strictImport(bp, unsigned, input);
    }
    case 'linked_release_id':
    case 'linked_release_number':
    case 'contradictory_kinds':
    case 'stale_attestation':
      return api.verifyCheckedBinding(dep, bp, bindings);
    case 'unsupported_revision': support.revisions = [1]; break;
    case 'required_evidence_field': support.requiredCoreFields = ['signatures']; break;
    case 'required_extension_absent': support.requiredExtensions = [procedureNamespace]; break;
    case 'extensions_array': support.extensions = []; break;
    case 'eligibility_array': support.eligibility = []; break;
    case 'procedure_missing_schema':
      rule.schema = null;
      return api.negotiateChecked(dep, depSupport, procedure);
    case 'procedure_mismatched_schema':
      rule.registration.schemaDigest = input.policy.release.contentDigest;
      return api.negotiateChecked(dep, depSupport, procedure);
    case 'procedure_predicate_false':
      rule.predicate = {op: 'eq', path: ['body','profile','profile_id'], value: 'example.profiles/other'};
      return api.strictImport(bp, dep, input);
    case 'procedure_predicate_true':
    case 'procedure_inventory_only': {
      if (change === 'procedure_predicate_true') {
        rule.predicate = {op: 'eq', path: ['body','profile','profile_id'], value: 'example.profiles/one'};
      }
      const result = api.negotiateChecked(dep, depSupport, procedure);
      const outcome = value(result);
      const [extension] = outcome.extensions;
      assert.equal(extension.disposition, 'checked');
      assert.ok(outcome.procedure);
      assert.equal(extension.semanticRule, vector.semantic_rule);
      return result;
    }
    case 'duplicate_key':
    case 'malformed_key':
    case 'mismatched_verification_key':
    case 'wrong_purpose':
    case 'wrong_producer_scope':
    case 'scoped_key_fingerprint':
    case 'public_key_fingerprint':
    case 'invalid_scoped_key_fingerprint': {
      const {signerScope, keys, required} = input.policy.blueprintSigners;
      const [key] = keys;
      const target = {purpose: 'blueprint', signerScope};
      if (change === 'scoped_key_fingerprint' || change === 'public_key_fingerprint') {
        const {purpose, signerScope: scope, ...publicKey} = key;
        const result = api.signerFingerprint(change === 'public_key_fingerprint' ? publicKey : key);
        assert.equal(value(result), required[0]);
        return result;
      }
      if (change === 'invalid_scoped_key_fingerprint') return api.signerFingerprint({...key, signerScope: ''});
      if (change === 'duplicate_key') keys.push(key);
      if (change === 'malformed_key') key.key = Buffer.alloc(1);
      if (change === 'mismatched_verification_key') key.key = input.policy.deploymentSigners.keys[0].key;
      if (change === 'wrong_purpose') target.purpose = 'deployment';
      if (change === 'wrong_producer_scope') target.signerScope = 'example.other';
      return api.verifyArtifactSignatures(bp, target, keys);
    }
    case 'duplicate_observation_malformed_recovery':
      return api.verifyCheckedBinding(dep, bp, {...bindings, observations: [read, read],
        recovery: [{...input.recovery[0], adapter: ''}]});
    case 'recovery_profiles_array':
      return api.verifyCheckedBinding(dep, bp, {...bindings, recoveryProfiles: []});
    case 'duplicate_recovery':
      return api.verifyCheckedBinding(dep, bp, {...bindings, recovery: [...bindings.recovery, ...bindings.recovery]});
    case 'unknown_observation':
      return api.verifyCheckedBinding(dep, bp, {...bindings, observations: [{...read, operation: 'example.missing'}, mutation]});
    case 'effect_schema_mismatch':
      return api.verifyCheckedBinding(dep, bp, {...bindings, observations: [read, {...mutation, resultSchema: {type: 'array'}}]});
    case 'bad_binding_inputs': return api.verifyCheckedBinding(dep, bp, null);
    case 'bad_time_limits': return api.verifyCheckedBinding(dep, bp, {...bindings, timeLimits: null});
    case 'malformed_required_operations':
      return api.verifyCheckedBinding(dep, bp, {...bindings, requiredOperations: null});
    case 'malformed_observation_list': return api.verifyCheckedBinding(dep, bp, {...bindings, observations: null});
    case 'malformed_observation_row': return api.verifyCheckedBinding(dep, bp, {...bindings, observations: [null]});
    case 'malformed_installed_inventory':
      return api.verifyCheckedBinding(dep, bp, {...bindings, installedBuilds: []});
    case 'wrong_installed_inventory_fields': {
      const {observedAt, ...installed} = bindings.installedBuilds;
      return api.verifyCheckedBinding(dep, bp, {...bindings, installedBuilds: {...installed, extra: true}});
    }
    case 'malformed_build_row':
      return api.verifyCheckedBinding(dep, bp, {...bindings, installedBuilds: {...bindings.installedBuilds, builds: [null]}});
    case 'undeclared_binding': return api.verifyCheckedBinding(dep, bp, bindings);
    case 'missing_compatibility_observation':
      return api.verifyCheckedCompatibility(dep, {observation: null, clock: input.clock, maximumAge: input.policy.timeLimits.observation});
    case 'mixed_revisions':
      return api.verifyCheckedBinding(dep, strictFixture(1).bp, bindings);
    case 'stale_installed_build':
      return api.verifyCheckedCompatibility(dep, {observation: input.installedBuilds,
        clock: input.clock + input.policy.timeLimits.observation + 1, maximumAge: input.policy.timeLimits.observation});
    case 'wrong_manifest_digest':
      return api.verifyCheckedProcedure(dep, {...procedure, inventory: {...procedure.inventory, manifestDigest: procedure.attempt}});
    case 'wrong_attempt':
      return api.verifyCheckedProcedure(dep, {...procedure, attempt: procedure.executionBoundary});
    case 'wrong_execution_boundary':
      return api.verifyCheckedProcedure(dep, {...procedure, executionBoundary: procedure.attempt});
    case 'wrong_phase':
      return api.verifyCheckedProcedure(dep, {...procedure, phase: 'returned'});
    case 'malformed_profiles':
      return api.verifyCheckedProcedure(dep, {...procedure, acceptedProfiles: ['bad']});
    case 'duplicate_profiles':
      return api.verifyCheckedProcedure(dep, {...procedure, acceptedProfiles: [...procedure.acceptedProfiles, ...procedure.acceptedProfiles]});
    case 'scalar_document':
      return api.verifyCheckedProcedure(dep, {...procedure, documents: {[procedure.attempt]: vector.value}});
    case 'procedure_documents_array':
      return api.verifyCheckedProcedure(dep, {...procedure, documents: []});
    case 'bad_document_key':
      procedure.documents = {bad: {type: 'agent-blueprint-protocol/procedure-configuration', nonce: 'a'.repeat(64)}};
      return vector.standalone ? api.verifyCheckedProcedure(dep, procedure) : api.strictImport(bp, dep, input);
    case 'document_missing_nonce':
      procedure.documents = {[procedure.attempt]: {type: 'agent-blueprint-protocol/procedure-configuration'}};
      return vector.standalone ? api.verifyCheckedProcedure(dep, procedure) : api.strictImport(bp, dep, input);
    case 'procedure_aggregate_bytes':
      procedure.children = Array.from({length: 6}, (_, i) => 'a'.repeat(4590000) + i);
      procedure.documents = Object.fromEntries(Array.from({length: 46}, (_, i) => {
        const document = {type: 'agent-blueprint-protocol/procedure-configuration', nonce: 'a'.repeat(64), data: 'x'.repeat(99000) + i};
        return [value(api.procedureDocumentCommitment(document)), document];
      }));
      return api.strictImport(bp, dep, input);
    case 'actual_money_obligation': {
      input.policy.maximumImpact = 'money';
      const checked = value(api.strictImport(bp, dep, input));
      const scope = value(api.importScope(checked));
      const {binding: {operations: [operation]}} = value(api.importEvidence(checked, scope));
      assert.equal(operation.impact, 'ordinary');
      const context = {scope, clock: input.clock, lifecycle: input.lifecycle};
      const request = {...callFor(scope, operation), impact: 'money', maximumImpact: 'money'};
      const sent = value(api.checkCall(checked, context, request));
      assert.equal(sent.bounds.effect_impact_ceiling, 'money');
      const result = api.checkCall(checked, context, {...request, phase: 'returned', resultBytes: Buffer.from('{}'),
        expectedCommitment: sent.commitment, resultClassification: request.classification});
      const returned = value(result);
      assert.equal(returned.commitment, sent.commitment);
      assert.deepEqual(returned.bounds, sent.bounds);
      const changed = {...request, impact: 'ordinary', phase: 'returned', resultBytes: Buffer.from('{}'),
        expectedCommitment: sent.commitment, resultClassification: request.classification};
      assert.deepEqual(api.checkCall(checked, context, changed),
        {ok: false, error: {code: 'digest_mismatch', subject: ['call','expected_commitment']}});
      return result;
    }
    default:
      assert.ok(vector.field, vector.name);
      support.coreFields = support.coreFields.filter(field => field !== vector.field);
  }
  return api.negotiateChecked(vector.side === 'deployment' ? dep : bp, support);
}

const standaloneEntries = new Set(['artifact','binding','call_context','call_outcome','compatibility','inventory','lifecycle','negotiation','omission','parity','procedure','replay','report','schema','signature']);
const standaloneFailures = [];
for (const vector of strictVectors.filter(row => standaloneEntries.has(row.entry))) {
  try {
    const result = standaloneVector(vector);
    if (vector.code) {
      const subject = vector.subject.map(part => part === '@procedure' ? procedureNamespace : part);
      assert.deepEqual(result, {ok: false, error: {code: vector.code, subject}}, vector.name);
    }
    else value(result);
  } catch (error) {
    standaloneFailures.push(new Error(vector.name, {cause: error}));
  }
}
if (standaloneFailures.length) throw new AggregateError(standaloneFailures, 'Shared strict vectors');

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
      const makeCall = operation => callFor(scope, operation);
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
        call_changed_argument: {...returned, argumentBytes: Buffer.from(' {}')},
        call_invalid_argument_instance: {...call, argumentBytes: Buffer.from('[]')},
        call_invalid_result_instance: {...returned, resultBytes: Buffer.from('[]')},
        call_excessive_impact: {...call, impact: 'money'},
        call_classification_above_ceiling: {...call, classification: {ordinal: 'confidential', markers: []}},
        call_wrong_mutation_recovery: {...makeCall(mutation), effectOwnerAdapter: 'example.other'},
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
