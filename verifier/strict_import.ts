// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { types } from "node:util";
import type { BoundSet, Result, Cost, Classification, Intersection, JsonValue } from './facade.ts';
import { intersect } from './facade.ts';
import {
  checkedArtifact, dataFields, freezeJson, guarded, isPlainRecord, keyIdentifier, ownedBytes, scopedKeys,
  verifyCheckedSignatures, type ArtifactKind, type CheckedBlueprint, type CheckedDeployment,
  type CheckedState, type ScopedKey, type VerifiedSignature,
} from './checked_artifact.ts';
import { fromTagged, hash, toTagged, type Domain } from './digest.ts';
import { encode } from './canonical.ts';
import { decode } from './decode.ts';
import { plain, snapshotJson, SnapshotError, tagged } from './plain.ts';
import { member, memberString } from './corpus.ts';
import { parseTimestamp } from './timestamp.ts';
import { type Value } from './value.ts';
import * as schema from './schema.ts';
import * as predicate from './predicate.ts';
import * as compatibility from './compatibility.ts';
import * as negotiation from './negotiation.ts';
import * as procedure from './procedure.ts';
import { PROCEDURE_NAMESPACE as NAMESPACE } from './procedure_contract.ts';
import { PROCEDURE_NOT_VERIFIED } from './procedure_contract.ts';
import { entry as compiledEntry } from './registry.ts';
import { fingerprint } from './signature.ts';
import { lift } from './reconcile.ts';

type Impact = NonNullable<BoundSet['effect_impact_ceiling']>;
type Disclosure = NonNullable<BoundSet['disclosure_ceiling']>;
type Phase = 'before_send' | 'returned';
type Side = ArtifactKind;
type ByteSource = 'received_bytes' | 'encoded_draft';
type JsonObject = Readonly<Record<string, JsonValue>>;
type EligibilityField = 'beneficiary' | 'owner' | 'runtimePrincipal';

/**
 * The independently pinned signer scope, keys and required fingerprints for one artifact.
 * @since 1.7.0
 */
export interface SignerRequirement {
  readonly signerScope: string;
  readonly keys: readonly ScopedKey[];
  readonly required: readonly string[];
  readonly additional: readonly string[];
}

/**
 * The publisher and Blueprint release selected by the host.
 * @since 1.7.0
 */
export type ReleaseRule = {
  readonly kind: 'exact'; readonly publisher: string; readonly blueprintId: string;
  readonly releaseNumber: number; readonly contentDigest: string;
} | {
  readonly kind: 'minimum'; readonly publisher: string; readonly blueprintId: string;
  readonly releaseNumber: number; readonly contentDigest: null;
};

/**
 * A specific comparison the host can permit the verifier to omit.
 * @since 1.7.0
 */
export type SkipKey =
  | readonly ['received_bytes', Side]
  | readonly ['installed_builds', 'deployment']
  | readonly ['descriptor_observation' | 'observation_freshness' | 'schema_observation', string]
  | readonly ['optional_extension', Side, string];

/**
 * One exact omission and its reason.
 * @since 1.7.0
 */
export interface ImportSkip {
  readonly check: SkipKey;
  readonly reason: 'encoded_draft' | 'missing_observation' | 'payload_retained' | 'payload_quarantined';
}

/**
 * Host-selected maximum ages in milliseconds.
 * @since 1.7.0
 */
export interface TimeLimits {
  readonly lifecycle: number;
  readonly signature: number;
  readonly attestation: number;
  readonly observation: number;
}

/**
 * A predicate and its declared subject, selected by the host.
 * @since 1.7.0
 */
export interface SemanticRule {
  readonly kind: string;
  readonly schema: JsonValue;
  readonly predicate: JsonValue;
}

/**
 * The registration, schema and semantic rule for one extension.
 * @since 1.7.0
 */
export interface ExtensionRule {
  readonly registration: Readonly<negotiation.RegistryEntryInput> & {readonly namespace: string};
  readonly schema: JsonValue;
  readonly predicate: JsonValue | null;
}

/**
 * The revisions, members and extension rules supported for one artifact side.
 * @since 1.7.0
 */
export interface StrictSupport {
  readonly revisions: readonly (1 | 2)[];
  readonly coreFields: readonly string[];
  readonly requiredCoreFields: readonly string[];
  readonly requiredExtensions: readonly string[];
  readonly extensions: Readonly<Record<string, ExtensionRule>>;
  readonly eligibility: Readonly<Partial<Record<EligibilityField, readonly SemanticRule[]>>>;
}

/**
 * The stable signer, release, negotiation, binding and impact policy for an import.
 * @since 1.7.0
 */
export interface ImportPolicy {
  readonly name: string;
  readonly blueprintSigners: SignerRequirement;
  readonly deploymentSigners: SignerRequirement;
  readonly release: ReleaseRule;
  readonly blueprintSupport: StrictSupport;
  readonly deploymentSupport: StrictSupport;
  readonly requiredOperations: readonly string[];
  readonly skippable: readonly SkipKey[];
  readonly hostBounds: Required<BoundSet>;
  readonly protectedClamp: 'deny' | 'acknowledge';
  readonly maximumImpact: Impact;
  readonly timeLimits: TimeLimits;
  readonly recoveryProfiles: Readonly<Record<string, string>>;
}

/**
 * The host's lifecycle record for an exact artifact digest.
 * @since 1.7.0
 */
export interface ArtifactLifecycle {
  readonly side: Side;
  readonly signerScope: string;
  readonly digest: string;
  readonly state: 'active' | 'draft' | 'revoked' | 'retired';
}

/**
 * The host's lifecycle record for a key in one signer scope.
 * @since 1.7.0
 */
export interface KeyLifecycle {
  readonly purpose: Side;
  readonly signerScope: string;
  readonly fingerprint: string;
  readonly state: 'active' | 'revoked' | 'retired';
  readonly notBefore: number;
  readonly notAfter: number;
}

/**
 * Timestamped lifecycle observations supplied by the host.
 * @since 1.7.0
 */
export interface LifecycleSnapshot {
  readonly observedAt: number;
  readonly validUntil: number;
  readonly artifacts: readonly ArtifactLifecycle[];
  readonly keys: readonly KeyLifecycle[];
}

/**
 * The artifact and key lifecycle records compared during import.
 * @since 1.7.0
 */
export interface LifecycleFacts extends LifecycleSnapshot {
  readonly clock: number;
}

/**
 * The host's timestamped adapter, descriptor and schema observation for one binding.
 * @since 1.7.0
 */
export interface BindingObservation {
  readonly deploymentDigest: string;
  readonly operation: string;
  readonly adapter: string;
  readonly observedAt: number;
  readonly descriptorDigest: string | null;
  readonly argumentSchema: JsonValue;
  readonly resultSchema: JsonValue;
}

/**
 * One build identified by an exact kind, name, version and digest.
 * @since 1.7.0
 */
export type BuildIdentity = {
  readonly kind: string;
  readonly name: string;
  readonly version: string;
  readonly digest: string;
};

/**
 * The host's timestamped observation of a Deployment's installed builds.
 * @since 1.7.0
 */
export interface InstalledBuilds {
  readonly deploymentDigest: string;
  readonly observedAt: number;
  readonly builds: readonly BuildIdentity[];
}

/**
 * An observed recovery interface and adapter build for one mutation.
 * @since 1.7.0
 */
export interface RecoveryObservation {
  readonly deploymentDigest: string;
  readonly operation: string;
  readonly adapter: string;
  readonly effectOwnerAdapter: string;
  readonly observedAt: number;
  readonly build: BuildIdentity;
  readonly interfaceDigest: string;
  readonly statusLookup: 'observed' | 'unsupported' | 'indeterminate';
}

/**
 * The recovery interface, owner and build comparisons performed for one mutation.
 * @since 1.7.0
 */
export interface RecoveryFacts {
  readonly operation: string;
  readonly observedAt: number;
  readonly effectOwnerAdapter: string;
  readonly build: BuildIdentity;
  readonly interfaceDigest: string;
  readonly effectOwnerCheck: 'matched';
  readonly buildCheck: 'matched';
}

/**
 * The host inventory for one Deployment, attempt, execution boundary and phase.
 * @since 1.7.0
 */
export interface ProcedureInventory {
  readonly manifestDigest: string;
  readonly attempt: string;
  readonly executionBoundary: string;
  readonly phase: Phase;
  readonly builds: readonly BuildIdentity[];
  readonly instances: readonly JsonObject[];
}

/**
 * A Procedure inventory and the context the host expects it to match.
 * @since 1.7.0
 */
export interface ProcedureInventoryInputs {
  readonly inventory: ProcedureInventory;
  readonly attempt: string;
  readonly executionBoundary: string;
  readonly phase: Phase;
  readonly acceptedProfiles: readonly string[];
  readonly children: readonly string[];
  readonly documents: Readonly<Record<string, JsonValue>>;
}

/**
 * The policy, clock, lifecycle, observations and exact omissions supplied by the host.
 * @since 1.7.0
 */
export interface ImportInputs {
  readonly policy: ImportPolicy;
  readonly clock: number;
  readonly lifecycle: LifecycleSnapshot;
  readonly bindingObservations: readonly BindingObservation[];
  readonly installedBuilds: InstalledBuilds | null;
  readonly recovery: readonly RecoveryObservation[];
  readonly procedure: ProcedureInventoryInputs | null;
  readonly acknowledgments: readonly ImportSkip[];
}

/**
 * The verified content and canonical snapshot digests and their byte source.
 * @since 1.7.0
 */
export interface ArtifactIdentity {
  readonly contentDigest: string;
  readonly snapshotDigest: string;
  readonly source: ByteSource;
}

/**
 * The identities the host retains to open a checked import.
 * @since 1.7.0
 */
export interface ImportScope {
  readonly blueprint: ArtifactIdentity;
  readonly deployment: ArtifactIdentity;
  readonly policyDigest: string;
  readonly inputDigest: string;
}

/**
 * A lifecycle or retention notice from strict extension negotiation.
 * @since 1.7.0
 */
export type ExtensionNotice = 'extension_deprecated' | 'extension_retired' | 'extension_unknown_optional_retained';

/**
 * The registration, schema and semantic checks performed for one extension.
 * @since 1.7.0
 */
export interface ExtensionFact {
  readonly side: Side;
  readonly namespace: string;
  readonly lifecycle: 'reserved' | 'active' | 'deprecated' | 'retired' | 'unregistered';
  readonly schemaDigest: string | null;
  readonly semanticRule: string | null;
  readonly disposition: 'checked' | 'retained' | 'quarantined';
  readonly notices: readonly ExtensionNotice[];
}

/**
 * The identity of the host rule used for one eligibility kind.
 * @since 1.7.0
 */
export interface EligibilityFact {
  readonly field: string;
  readonly kind: string;
  readonly ruleDigest: string;
}

/**
 * The checked Procedure context, inventory commitment and comparisons.
 * @since 1.7.0
 */
export interface ProcedureInventoryFacts {
  readonly commitment: string;
  readonly manifestDigest: string;
  readonly attempt: string;
  readonly executionBoundary: string;
  readonly phase: Phase;
  readonly facts: ProcedureFacts;
}

/**
 * The revision, member support and semantic comparisons for one artifact.
 * @since 1.7.0
 */
export interface StrictOutcome {
  readonly side: Side;
  readonly revision: 1 | 2;
  readonly coreFields: readonly string[];
  readonly extensions: readonly ExtensionFact[];
  readonly eligibility: readonly EligibilityFact[];
  readonly procedure: ProcedureInventoryFacts | null;
}

/**
 * The signed binding identities and host comparisons for one operation.
 * @since 1.7.0
 */
export interface OperationBinding {
  readonly operation: string;
  readonly kind: string;
  readonly impact: Impact;
  readonly adapter: string;
  readonly descriptorDigest: string;
  readonly schemaDigest: string;
  readonly attestedAt: number;
  readonly selected: boolean;
  readonly observation: BindingObservation | null;
  readonly schemaLinkage: 'verified' | 'undefined_revision_1' | 'skipped';
  readonly recovery: RecoveryFacts | null;
}

/**
 * The linked release and the binding, recovery and build facts compared.
 * @since 1.7.0
 */
export interface BindingFacts {
  readonly release: {readonly blueprintId: string; readonly releaseNumber: number; readonly contentDigest: string};
  readonly operations: readonly OperationBinding[];
  readonly installedBuilds: readonly BuildIdentity[] | null;
  readonly skips: readonly ImportSkip[];
}

/**
 * A fact the host is responsible for establishing.
 * @since 1.7.0
 */
export type ImportHostFact =
  | 'tenancy' | 'live_policy' | 'authority' | 'effect_ownership'
  | 'execution' | 'billing' | 'evaluation_truth' | 'signature_created_at';

/**
 * The comparison evidence and exact omissions from one scoped import. Authorization stays separate.
 * @since 1.7.0
 */
export interface ImportEvidence {
  readonly scope: ImportScope;
  readonly signatures: readonly VerifiedSignature[];
  readonly negotiation: readonly StrictOutcome[];
  readonly release: ReleaseRule;
  readonly binding: BindingFacts;
  readonly procedure: ProcedureInventoryFacts | null;
  readonly bounds: Intersection;
  readonly lifecycle: LifecycleFacts;
  readonly acknowledgments: readonly ImportSkip[];
  readonly notVerified: readonly ImportHostFact[];
}

declare const importType: unique symbol;
/**
 * A verifier-issued handle that holds private snapshot and verification state.
 * Retain the scope from the host's own import and supply it to read evidence or check a call.
 * @since 1.7.0
 */
export interface CheckedImport {readonly [importType]: true}

/**
 * The Procedure instance, child and build comparisons performed.
 * @since 1.7.0
 */
export interface ProcedureFacts {
  readonly profileDigest: string;
  readonly instances: readonly {
    readonly id: string;
    readonly basis: string;
    readonly assurance: 'measured' | 'attested' | 'configured' | 'observed' | 'asserted';
    readonly validity: Readonly<Record<string, string>> | null;
    readonly checked: readonly ('declaration' | 'documents' | 'pairing' | 'relations')[];
  }[];
  readonly children: readonly {
    readonly parentDigest: string;
    readonly id: string;
    readonly deploymentDigest: string;
  }[];
  readonly builds: readonly BuildIdentity[];
  readonly notVerified: readonly (typeof PROCEDURE_NOT_VERIFIED)[number][];
}

interface ImportState {
  blueprint: CheckedState;
  deployment: CheckedState;
  inputs: ImportInputs;
  evidence: ImportEvidence;
}

type Failure = {ok: false; e: string; subject?: readonly (string | number)[]};
const imports = new WeakMap<CheckedImport, ImportState>();
const maximumImportBytes = 32_000_000;
const sides = ['blueprint', 'deployment'] as const;
const impacts = ['ordinary', 'money', 'authority', 'secret'] as const;
const classification = ['public', 'internal', 'confidential', 'restricted'] as const;
const disclosures = ['none', 'summary', 'detail', 'full'] as const;
const hostOwned: readonly ImportHostFact[] = ['tenancy','live_policy','authority','effect_ownership','execution','billing','evaluation_truth','signature_created_at'];
const fields = (value: unknown, names: readonly string[], subject?: readonly string[]) => {
  dataFields(value, names, subject);
};
const utf8 = (left: string, right: string) => Buffer.compare(Buffer.from(left), Buffer.from(right));

function ensure(condition: unknown, code: string, subject: readonly (string | number)[]): asserts condition {
  if (!condition) throw new SnapshotError(code, subject);
}

function fail(failure: Failure, prefix: readonly (string | number)[] = []): never {
  throw new SnapshotError(failure.e, [...prefix, ...(failure.subject ?? [])]);
}

function captured<T>(value: unknown): T {
  const snapshot = snapshotJson(value);
  if (!snapshot.ok) fail(snapshot);
  return plain(snapshot.v) as T;
}

function safe(value: number): boolean {
  return Number.isSafeInteger(value) && value >= 0;
}

function hasDigest(value: string): boolean {
  return fromTagged(value).ok;
}

function fresh(observed: number, now: number, age: number): boolean {
  return observed <= now && now - observed <= age;
}

function wireTime(text: unknown, subject: string[]): number {
  const parsed = parseTimestamp(text);
  ensure(parsed !== null, 'invalid_type', subject);
  return parsed;
}

function unique(rows: readonly unknown[], max: number, key: (row: any) => string = String): boolean {
  return Array.isArray(rows) && rows.length <= max && new Set(rows.map(key)).size === rows.length;
}

function names(rows: readonly string[]): boolean {
  return unique(rows, 128) && rows.every(keyIdentifier);
}

function digestOf(domain: Domain, data: unknown): string {
  const encoded = encode(tagged(data));
  if (!encoded.ok) fail(encoded);
  return toTagged(hash(domain, Buffer.from(encoded.v)));
}

const plainFields = new Set(['schema', 'predicate', 'argumentSchema', 'resultSchema', 'documents', 'instances']);
const namedFields = new Set(['recoveryProfiles', 'extensions']);

function wireProjection(value: unknown, preserveNames = false): unknown {
  if (value instanceof Uint8Array) return Buffer.from(value).toString('base64url');
  if (Array.isArray(value)) return value.map(item => wireProjection(item));
  if (value === null || typeof value !== 'object') return value;
  return Object.fromEntries(Object.entries(value).map(([key, entry]) => {
    if (preserveNames) return [key, wireProjection(entry)];
    const name = key.replace(/[A-Z]/g, letter => '_' + letter.toLowerCase());
    return [name, plainFields.has(key) ? entry : wireProjection(entry, namedFields.has(key))];
  }));
}

function normalizeScope(snapshot: CheckedState): ArtifactIdentity {
  const {contentDigest, snapshotDigest, source} = snapshot;
  return {contentDigest, snapshotDigest, source};
}

function sameScope(expected: ImportScope, supplied: ImportScope): boolean {
  fields(supplied, ['blueprint','deployment','policyDigest','inputDigest']);
  return expected.policyDigest === supplied.policyDigest && expected.inputDigest === supplied.inputDigest &&
    sides.every(side => {
      const pinned = supplied[side];
      fields(pinned, ['contentDigest','snapshotDigest','source']);
      const actual = expected[side];
      return pinned.contentDigest === actual.contentDigest && pinned.snapshotDigest === actual.snapshotDigest &&
        pinned.source === actual.source;
    });
}

function signerInput(input: unknown, purpose: Side): SignerRequirement {
  let signer: SignerRequirement;
  try {
    const inputFields = dataFields(input, ['signerScope', 'keys', 'required', 'additional']);
    signer = {
      signerScope: inputFields.signerScope as string,
      keys: scopedKeys(inputFields.keys as readonly ScopedKey[]),
      required: captured<string[]>(inputFields.required),
      additional: captured<string[]>(inputFields.additional),
    };
  } catch (error) {
    if (error instanceof SnapshotError) {
      throw new SnapshotError('invalid_type', ['policy', purpose, 'signers']);
    }
    throw error;
  }
  verifySignerInput(signer, purpose);
  return signer;
}

function captureObservations(input: unknown): BindingObservation[] {
  const subject = ['observations'];
  ensure(!types.isProxy(input) && Array.isArray(input) && Object.getPrototypeOf(input) === Array.prototype &&
    input.length <= 128 && Reflect.ownKeys(input).length === input.length + 1, 'invalid_type', subject);
  const rows: BindingObservation[] = [];
  let schemaBytes = 0;
  const captureSchema = (value: unknown): JsonValue => {
    const read = snapshotJson(value);
    if (!read.ok) fail(read, subject);
    const bytes = encode(read.v);
    if (!bytes.ok) fail(bytes, subject);
    schemaBytes += Buffer.byteLength(bytes.v);
    ensure(schemaBytes <= maximumImportBytes, 'ceiling:bytes', ['inputs']);
    return plain(read.v);
  };
  for (let index = 0; index < input.length; index++) {
    const row = Object.getOwnPropertyDescriptor(input, String(index));
    ensure(row?.enumerable && Object.hasOwn(row, 'value'), 'invalid_type', subject);
    const {argumentSchema, resultSchema, ...identity} = dataFields(row.value, [
      'deploymentDigest','operation','adapter','observedAt','descriptorDigest','argumentSchema','resultSchema',
    ], subject);
    rows.push({...captured<Omit<BindingObservation, 'argumentSchema' | 'resultSchema'>>(identity),
      argumentSchema: captureSchema(argumentSchema), resultSchema: captureSchema(resultSchema),
    });
  }
  return rows;
}

function captureInputs(input: ImportInputs): ImportInputs {
  const values = dataFields(input, [
    'policy', 'clock', 'lifecycle', 'bindingObservations', 'installedBuilds',
    'recovery', 'procedure', 'acknowledgments',
  ]);
  const rawPolicy = dataFields(values.policy, [
    'name', 'blueprintSigners', 'deploymentSigners', 'release', 'blueprintSupport',
    'deploymentSupport', 'requiredOperations', 'skippable', 'hostBounds', 'protectedClamp',
    'maximumImpact', 'timeLimits', 'recoveryProfiles',
  ]);
  ensure(keyIdentifier(rawPolicy.name) && impacts.some(value => value === rawPolicy.maximumImpact) &&
    ['deny', 'acknowledge'].some(value => value === rawPolicy.protectedClamp), 'invalid_type', ['policy']);
  const blueprintSigners = signerInput(rawPolicy.blueprintSigners, 'blueprint');
  const deploymentSigners = signerInput(rawPolicy.deploymentSigners, 'deployment');
  const {blueprintSigners: _bp, deploymentSigners: _dep, ...rest} = rawPolicy;
  const policy = {
    ...captured<Omit<ImportPolicy, 'blueprintSigners' | 'deploymentSigners'>>(rest),
    blueprintSigners, deploymentSigners,
  };
  validatePolicy(policy);
  const {policy: _raw, procedure: rawProcedure, bindingObservations, ...facts} = values;
  const host = captured<Omit<ImportInputs, 'policy' | 'procedure' | 'bindingObservations'>>(facts);
  const capturedInputs: ImportInputs = {...host, policy, procedure: null,
    bindingObservations: captureObservations(bindingObservations)};
  bindingInputsShape(bindingInputs(capturedInputs));
  validateLifecycle(host.lifecycle);
  validateAcks(host.acknowledgments);
  const procedure = rawProcedure === null ? null : captureProcedure(rawProcedure, ['procedure']);
  return {...capturedInputs, procedure};
}

function verifySignerInput(signer: SignerRequirement, purpose: Side): void {
  const subject = ['policy', purpose, 'signers'];
  ensure(Array.isArray(signer.required) && Array.isArray(signer.additional), 'invalid_type', subject);
  const all = [...signer.required, ...signer.additional];
  ensure(keyIdentifier(signer.signerScope) && signer.required.length > 0 &&
    unique(signer.required, 16) && unique(signer.additional, 64) && unique(all, 80) &&
    all.every(hasDigest) && signer.keys.length > 0 &&
    signer.keys.every(key => key.purpose === purpose && key.signerScope === signer.signerScope),
    'invalid_type', subject);
  const fingerprints = new Set(signer.keys.map(fingerprint));
  ensure(fingerprints.size === all.length && all.every(value => fingerprints.has(value)),
    'signature_not_verified', subject);
}

function validatePolicy(policy: ImportPolicy): void {
  const release = policy.release;
  fields(release, ['kind', 'publisher', 'blueprintId', 'releaseNumber', 'contentDigest'], ['policy', 'release']);
  ensure(keyIdentifier(release.publisher) && keyIdentifier(release.blueprintId) &&
    safe(release.releaseNumber) && release.releaseNumber > 0 &&
    (release.kind === 'minimum' ? release.contentDigest === null :
      release.kind === 'exact' && hasDigest(release.contentDigest)),
    'invalid_type', ['policy', 'release']);
  validateSupport(policy.blueprintSupport);
  validateSupport(policy.deploymentSupport);
  ensure(unique(policy.skippable, 768, row => JSON.stringify(row)) && policy.skippable.every(skipKey),
    'invalid_type', ['policy', 'skippable']);
  fields(policy.hostBounds, [
    'max_attempts', 'max_concurrency', 'max_depth', 'max_descendants', 'max_elapsed_ms',
    'max_fan_out', 'max_tokens', 'max_cost', 'classification_ceiling', 'authority_trait',
    'approval_trait', 'effect_impact_ceiling', 'disclosure_ceiling',
  ]);
}

function skipKey(value: SkipKey): boolean {
  if (!Array.isArray(value)) return false;
  const [kind, first, second] = value;
  if (kind === 'optional_extension') return value.length === 3 && sides.includes(first as Side) && keyIdentifier(second) && !second.includes('*');
  if (value.length !== 2) return false;
  if (kind === 'received_bytes') return sides.includes(first as Side);
  if (kind === 'installed_builds') return first === 'deployment';
  return ['descriptor_observation', 'schema_observation', 'observation_freshness'].includes(kind) && keyIdentifier(first) && !first.includes('*');
}

function validateAcks(acks: readonly ImportSkip[]): void {
  ensure(Array.isArray(acks) && acks.length <= 768, 'invalid_type', ['acknowledgments']);
  for (const ack of acks) {
    fields(ack, ['check', 'reason'], ['acknowledgments']);
    ensure(skipKey(ack.check), 'invalid_type', ['acknowledgments']);
    const kind = ack.check[0];
    const reasons = kind === 'received_bytes' ? ['encoded_draft'] :
      kind === 'optional_extension' ? ['payload_retained', 'payload_quarantined'] : ['missing_observation'];
    ensure(reasons.includes(ack.reason), 'invalid_type', ['acknowledgments']);
  }
  ensure(unique(acks, 768, ack => JSON.stringify(ack.check)), 'invalid_type', ['acknowledgments']);
}

function validateLifecycle(snapshot: LifecycleSnapshot): void {
  fields(snapshot, ['observedAt', 'validUntil', 'artifacts', 'keys'], ['lifecycle']);
  ensure(Number.isSafeInteger(snapshot.observedAt) && Number.isSafeInteger(snapshot.validUntil) && snapshot.observedAt <= snapshot.validUntil,
    'lifecycle_state_invalid', ['lifecycle']);
  ensure(Array.isArray(snapshot.artifacts) && snapshot.artifacts.length <= 128, 'invalid_type', ['lifecycle', 'artifacts']);
  ensure(Array.isArray(snapshot.keys) && snapshot.keys.length <= 128, 'invalid_type', ['lifecycle', 'keys']);
  for (const row of snapshot.artifacts) {
    fields(row, ['side', 'signerScope', 'digest', 'state'], ['lifecycle', 'artifacts']);
    ensure(sides.includes(row.side) && keyIdentifier(row.signerScope) && hasDigest(row.digest) &&
      ['active','draft','retired','revoked'].includes(row.state), 'invalid_type', ['lifecycle','artifacts']);
  }
  for (const row of snapshot.keys) {
    fields(row, ['purpose', 'signerScope', 'fingerprint', 'state', 'notBefore', 'notAfter'], ['lifecycle', 'keys']);
    ensure(sides.includes(row.purpose) && keyIdentifier(row.signerScope) && hasDigest(row.fingerprint) &&
      ['active','retired','revoked'].includes(row.state) && Number.isSafeInteger(row.notBefore) &&
      Number.isSafeInteger(row.notAfter) && row.notBefore <= row.notAfter, 'invalid_type', ['lifecycle','keys']);
  }
  ensure(unique(snapshot.artifacts, 128, artifactLifecycleKey), 'duplicate_member', ['lifecycle','artifacts']);
  ensure(unique(snapshot.keys, 128, keyLifecycleKey), 'duplicate_member', ['lifecycle','keys']);
}

function artifactLifecycleKey(row: ArtifactLifecycle): string {
  return JSON.stringify([row.side, row.signerScope, row.digest]);
}

function keyLifecycleKey(row: KeyLifecycle): string {
  return JSON.stringify([row.purpose, row.signerScope, row.fingerprint]);
}

function verifyLifecycle(
  bp: CheckedState, dep: CheckedState, policy: ImportPolicy, signatures: readonly VerifiedSignature[],
  snapshot: LifecycleSnapshot, now: number,
): LifecycleFacts {
  ensure(now <= snapshot.validUntil && fresh(snapshot.observedAt, now, policy.timeLimits.lifecycle),
    'lifecycle_state_invalid', ['lifecycle']);
  const artifacts: ArtifactLifecycle[] = [];
  for (const [artifact, signers] of [[bp, policy.blueprintSigners], [dep, policy.deploymentSigners]] as const) {
    const row = snapshot.artifacts.find(row => row.side === artifact.kind && row.signerScope === signers.signerScope &&
      row.digest === artifact.contentDigest);
    ensure(row?.state === 'active', 'lifecycle_state_invalid', [artifact.kind, 'lifecycle']);
    artifacts.push(row);
  }
  const lifecycle = member(dep.value, 'lifecycle')!;
  const activation = parseTimestamp(memberString(lifecycle, 'activated_at'));
  ensure(memberString(lifecycle, 'state') === 'active' && activation !== null && activation <= now,
    'lifecycle_state_invalid', ['deployment', 'lifecycle']);

  const comparedKeys = new Map<string, KeyLifecycle>();
  for (const signature of signatures) {
    const attrs = signature.attributes;
    const row = snapshot.keys.find(key => key.purpose === attrs.purpose &&
      key.signerScope === signature.signerScope && key.fingerprint === signature.keyFingerprint);
    const created = parseTimestamp(attrs.createdAt);
    ensure(row?.state === 'active' && created !== null && row.notBefore <= created &&
      now <= row.notAfter && fresh(created, now, policy.timeLimits.signature),
      'signature_not_verified', [attrs.purpose, 'signatures', 'created_at']);
    comparedKeys.set(keyLifecycleKey(row), row);
  }
  return {clock: now, observedAt: snapshot.observedAt, validUntil: snapshot.validUntil, artifacts,
    keys: [...comparedKeys.values()]};
}

function verifyRelease(bp: CheckedState, policy: ImportPolicy): ReleaseRule {
  const {publisher, blueprintId, releaseNumber, contentDigest, kind} = policy.release;
  const actualId = memberString(bp.value, 'blueprint_id')!;
  const actualNumber = plain(member(bp.value, 'release_number')!) as number;
  ensure(publisher === policy.blueprintSigners.signerScope, 'invalid_constraint', ['release','publisher']);
  ensure(blueprintId === actualId, 'invalid_constraint', ['release','blueprint_id']);
  ensure(kind === 'minimum' ? actualNumber >= releaseNumber : actualNumber === releaseNumber,
    'invalid_constraint', ['release','release_number']);
  ensure(kind === 'minimum' || contentDigest === bp.contentDigest, 'digest_mismatch', ['release','content_digest']);
  return {kind: 'exact', publisher, blueprintId: actualId, releaseNumber: actualNumber, contentDigest: bp.contentDigest};
}

function contentPredicate(value: Value): boolean {
  const operator = memberString(value, 'op');
  if (operator === 'and') {
    const args = member(value, 'args');
    return args?.t === 'arr' && args.v.length > 0 && args.v.every(contentPredicate);
  }
  if (operator === null || !['eq','in','lt','lte','gt','gte'].includes(operator)) return false;
  const path = member(value, 'path');
  return path?.t === 'arr' && path.v.length > 1 && path.v[0]?.t === 'str' && path.v[0].v === 'body';
}

function ruleTerms(document: JsonValue, expression: JsonValue): boolean {
  if (!schema.parse(tagged(document), schema.dialect()).ok) return false;
  if (expression === null) return true;
  const rule = tagged(expression);
  return predicate.validate(rule, ['body']).ok && contentPredicate(rule);
}

function validateSupport(posture: StrictSupport): void {
  ensure(isPlainRecord(posture), 'invalid_type', ['support']);
  fields(posture, ['revisions','coreFields','requiredCoreFields','requiredExtensions','extensions','eligibility'], ['support']);
  ensure(unique(posture.revisions, 2) && posture.revisions.every(revision => [1,2].includes(revision)) &&
    names(posture.coreFields) && names(posture.requiredCoreFields) && names(posture.requiredExtensions) &&
    isPlainRecord(posture.extensions) && isPlainRecord(posture.eligibility) && Object.keys(posture.eligibility).length <= 3,
    'invalid_type', ['support']);
  const extensions = Object.entries(posture.extensions);
  ensure(extensions.length <= 128, 'invalid_type', ['support']);
  for (const [ns, value] of extensions.sort(([a], [b]) => utf8(a, b))) {
    fields(value, ['registration', 'schema', 'predicate'], ['support','extensions']);
    const row = value.registration;
    fields(row, ['namespace','owner','criticality','state','schemaDigest','a2aUri','promotedAtRevision'], ['support','extensions']);
    ensure(keyIdentifier(ns) && ns === row.namespace && keyIdentifier(row.owner) &&
      ['critical','optional'].includes(row.criticality) && ['reserved','active','deprecated','retired'].includes(row.state) &&
      (row.schemaDigest === null || hasDigest(row.schemaDigest)) &&
      (row.a2aUri === null || keyIdentifier(row.a2aUri)) &&
      (row.promotedAtRevision === null || safe(row.promotedAtRevision) && row.promotedAtRevision > 0),
      'invalid_type', ['support','extensions']);
    const compiled = compiledEntry(ns);
    ensure(!compiled || compiled.criticality === row.criticality, 'extension_criticality_conflict', ['support','extensions',ns]);
    ensure(!compiled || compiled.schema_digest === row.schemaDigest,
      'extension_schema_digest_mismatch', ['support','extensions',ns]);
    ensure(value.schema === null && value.predicate === null || ruleTerms(value.schema, value.predicate),
      'invalid_type', ['support','extensions']);
  }
  for (const [field, rules] of Object.entries(posture.eligibility)) {
    ensure(['beneficiary','owner','runtimePrincipal'].includes(field) && Array.isArray(rules) && rules.length <= 128,
      'invalid_type', ['support','eligibility']);
    for (const rule of rules) {
      fields(rule, ['kind','schema','predicate'], ['support','eligibility']);
      ensure(keyIdentifier(rule.kind) && rule.predicate !== null && ruleTerms(rule.schema, rule.predicate),
        'invalid_type', ['support','eligibility']);
    }
    ensure(unique(rules, 128, rule => rule.kind), 'invalid_type', ['support','eligibility']);
  }
}

const mandatoryCore = {
  blueprint: ['blueprint_id','release_number','producer','capability_requirements','effect_intents','ceilings',
    'classification_ceiling','input_ports','output_ports','output_contract','protocol_revision','required_core_fields','extensions'],
  deployment: ['blueprint_release','build_identities','eligibility','effect_owner','lifecycle',
    'tool_bindings','host_bounds','model_policy','protocol_revision','required_core_fields','extensions'],
};

function sideCheck<T>(side: Side, action: () => T): T {
  try {
    return action();
  } catch (error) {
    if (error instanceof SnapshotError) throw new SnapshotError(error.message, [side, ...error.subject]);
    throw error;
  }
}

function negotiateSnapshot(snapshot: CheckedState, posture: StrictSupport, context: ProcedureInventoryInputs | null): StrictOutcome {
  validateSupport(posture);
  ensure(posture.revisions.includes(snapshot.revision), 'protocol_revision_unsupported', ['protocol_revision']);
  const value = snapshot.value;
  const vocabulary = negotiation.VOCABULARIES.get(1)![snapshot.kind];
  const required = plain(member(value, 'required_core_fields')!) as string[];
  const coreFields = [...new Set([...mandatoryCore[snapshot.kind], ...posture.requiredCoreFields, ...required])].sort(utf8);
  for (const name of coreFields) {
    ensure(!vocabulary.evidence.includes(name), 'required_core_field_not_digest_covered', ['required_core_fields']);
    ensure(vocabulary.core.includes(name) && posture.coreFields.includes(name) && member(value, name) !== null,
      'required_core_field_unsupported', ['required_core_fields']);
  }

  const region = member(value, 'extensions') as Extract<Value, {t: 'obj'}>;
  const extensionRows = ['critical', 'optional'].flatMap(kind => {
    const values = member(region, kind) as Extract<Value, {t: 'obj'}>;
    return [...values.v].sort(([a], [b]) => utf8(a, b)).map(([namespace, body]) => ({kind, namespace, body}));
  });
  ensure(snapshot.kind !== 'blueprint' || extensionRows.every(row => row.namespace !== NAMESPACE),
    'extension_payload_forbidden', ['extensions']);
  const structural = negotiation.reservedSemanticsCheck(region.v);
  if (!structural.ok) fail(structural);
  for (const ns of [...posture.requiredExtensions].sort(utf8)) {
    ensure(extensionRows.some(row => row.namespace === ns), 'missing_required_field', ['extensions', ns]);
  }
  const held = Object.entries(posture.extensions);
  const support = {
    revisions: new Set<number>(posture.revisions), coreFields: new Set(posture.coreFields),
    registry: Object.fromEntries(held.map(([name, row]) => [name, row.registration])),
    schemas: Object.fromEntries(held.flatMap(([name, row]) => row.schema === null ? [] : [[name, tagged(row.schema)]])),
  };
  let procedureFacts: ProcedureInventoryFacts | null = null;
  const extensions: ExtensionFact[] = [];
  for (const {kind, namespace, body} of extensionRows) {
    const subject = ['extensions', kind, namespace];
    const entry = negotiation.resolveEntry(namespace, support);
    const lifecycle = entry?.state ?? 'unregistered';
    const rule = Object.hasOwn(posture.extensions, namespace) ? posture.extensions[namespace] : undefined;
    const active = lifecycle === 'active' || lifecycle === 'deprecated';
    let schemaDigest: string | null = null;
    let semanticRule: string | null = null;
    let disposition: ExtensionFact['disposition'] = 'retained';

    if (kind === 'critical') {
      ensure(entry && entry.state !== 'reserved', 'extension_unknown_critical', subject);
      ensure(entry.state !== 'retired', 'extension_retired', subject);
      ensure(entry.criticality === 'critical', 'extension_criticality_conflict', subject);
    } else {
      const optional = negotiation.optionalJudgment(namespace, support);
      if (optional === 'quarantine') disposition = 'quarantined';
      else if ('error' in optional) ensure(false, optional.error, subject);
    }

    if (entry && active && (kind === 'critical' || rule && rule.schema !== null)) {
      const checked = negotiation.criticalBodyCheck(entry, body, support, namespace);
      if (!checked.ok) fail(checked, subject);
      if (namespace === NAMESPACE) {
        ensure(context !== null, 'invalid_type', [...subject, 'inventory']);
        procedureFacts = verifyInventory(snapshot, context, subject);
        semanticRule = rule && rule.predicate !== null ? applyRule(rule, body, subject) : 'procedure';
      } else if (rule && rule.predicate !== null) {
        semanticRule = applyRule(rule, body, subject);
      } else {
        ensure(kind !== 'critical', 'extension_unknown_critical', subject);
      }
      schemaDigest = entry.schemaDigest;
      if (semanticRule !== null) disposition = 'checked';
    }
    ensure(!posture.requiredExtensions.includes(namespace) || disposition === 'checked',
      'extension_schema_unavailable', subject);

    const notices: ExtensionNotice[] = lifecycle === 'retired' ? ['extension_retired'] :
      lifecycle === 'deprecated' ? ['extension_deprecated'] :
      lifecycle === 'reserved' || lifecycle === 'unregistered' ? ['extension_unknown_optional_retained'] : [];
    extensions.push({side: snapshot.kind, namespace, lifecycle, schemaDigest, semanticRule, disposition, notices});
  }
  ensure((procedureFacts === null) === (context === null), 'binding_incomplete', ['procedure']);

  const eligibility: EligibilityFact[] = [];
  if (snapshot.kind === 'deployment') {
    const values = member(value, 'eligibility')!;
    for (const [input, field] of [
      ['beneficiary', 'beneficiary'], ['owner', 'owner'], ['runtimePrincipal','runtime_principal'],
    ] as const) {
      const subject = ['eligibility', field];
      const body = member(values, field)!;
      const kind = memberString(body, 'kind');
      const rule = posture.eligibility[input]?.find(rule => rule.kind === kind);
      ensure(kind !== null && rule, 'invalid_constraint', [...subject, 'kind']);
      const checked = schema.validateInstance(tagged(rule.schema), body, schema.dialect());
      if (!checked.ok) fail(checked, subject);
      eligibility.push({field, kind, ruleDigest: applyRule(rule, body, subject)});
    }
  }
  return {side: snapshot.kind, revision: snapshot.revision, coreFields, extensions, eligibility, procedure: procedureFacts};
}

function applyRule(rule: SemanticRule | ExtensionRule, body: Value, subject: string[]): string {
  const evaluated = predicate.evaluate(tagged(rule.predicate), new Map([['body', body]]));
  if (!evaluated.ok) fail(evaluated, subject);
  ensure(evaluated.v, 'invalid_constraint', [...subject, 'semantic_rule']);
  return digestOf('import_policy', wireProjection(rule));
}

/**
 * Checks host-required support and semantic rules against a checked artifact.
 * @since 1.7.0
 */
export function negotiateChecked(
  artifact: CheckedBlueprint | CheckedDeployment, posture: StrictSupport,
  inputs: ProcedureInventoryInputs | null = null,
): Result<StrictOutcome> {
  return guarded(() => {
    const snapshot = checkedArtifact(artifact);
    ensure(snapshot, 'invalid_type', ['artifact']);
    return freezeJson(negotiateSnapshot(snapshot, captured<StrictSupport>(posture),
      inputs === null ? null : captureProcedure(inputs)) as unknown as JsonValue) as unknown as StrictOutcome;
  });
}

function capturedChildren(value: unknown): string[] {
  ensure(Array.isArray(value) && !types.isProxy(value) && Object.getPrototypeOf(value) === Array.prototype &&
    value.length <= 255 && Reflect.ownKeys(value).length === value.length + 1, 'invalid_type', ['inputs', 'children']);
  const children: string[] = [];
  let size = 0;
  for (let i = 0; i < value.length; i++) {
    const property = Object.getOwnPropertyDescriptor(value, String(i));
    ensure(property?.enumerable && Object.hasOwn(property, 'value') && typeof property.value === 'string',
      'invalid_type', ['inputs', 'children']);
    const bytes = Buffer.byteLength(property.value);
    ensure(bytes <= 5_000_000 && (size += bytes) <= 32_000_000 &&
      Buffer.from(property.value).toString('utf8') === property.value, 'invalid_type', ['inputs', 'children']);
    children.push(property.value);
  }
  ensure(new Set(children).size === children.length, 'invalid_type', ['inputs']);
  return children;
}

function captureDocuments(input: unknown, limit: number): Readonly<Record<string, JsonValue>> {
  ensure(isPlainRecord(input), 'invalid_type', ['inputs']);
  const names = Reflect.ownKeys(input);
  ensure(names.length <= 1024, 'invalid_type', ['inputs']);
  let size = 0;
  const documents: [string, JsonValue][] = [];
  for (const name of names) {
    ensure(typeof name === 'string', 'invalid_type', ['inputs']);
    const property = Object.getOwnPropertyDescriptor(input, name);
    ensure(property?.enumerable && Object.hasOwn(property, 'value'), 'invalid_type', ['inputs','documents']);
    const read = snapshotJson(property.value);
    if (!read.ok) fail(read, ['inputs','documents']);
    const bytes = encode(read.v);
    if (!bytes.ok) fail(bytes, ['inputs','documents']);
    size += Buffer.byteLength(bytes.v);
    ensure(size <= limit, 'ceiling:bytes', ['inputs']);
    documents.push([name, plain(read.v)]);
  }
  return Object.fromEntries(documents);
}

function captureProcedure(input: unknown, subject: readonly string[] = ['inputs']): ProcedureInventoryInputs {
  const {children: rawChildren, documents, ...fields} = dataFields(input, [
    'inventory','attempt','executionBoundary','phase','acceptedProfiles','children','documents',
  ], subject);
  const children = capturedChildren(rawChildren);
  const childBytes = children.reduce((size, child) => size + Buffer.byteLength(child), 0);
  return {
    ...captured<Omit<ProcedureInventoryInputs, 'children' | 'documents'>>(fields),
    children,
    documents: captureDocuments(documents, 32_000_000 - childBytes),
  };
}

function validateInventory(inventory: ProcedureInventory): void {
  fields(inventory, ['manifestDigest','attempt','executionBoundary','phase','builds','instances'], ['inventory']);
  ensure([inventory.manifestDigest, inventory.attempt, inventory.executionBoundary].every(hasDigest) &&
    ['before_send','returned'].includes(inventory.phase) &&
    Array.isArray(inventory.builds) && inventory.builds.length <= 128 && inventory.builds.every(checkBuild) &&
    Array.isArray(inventory.instances) && inventory.instances.length <= 1024 &&
    inventory.instances.every(instance => instance !== null && typeof instance === 'object' && !Array.isArray(instance)),
    'invalid_type', ['inventory']);
}

function inventoryCommitment(inventory: ProcedureInventory): string {
  validateInventory(inventory);
  return digestOf('procedure_inventory', wireProjection(inventory));
}

/**
 * Identifies a Procedure inventory including attempt, boundary and phase.
 * @since 1.7.0
 */
export function procedureInventoryCommitment(inventory: ProcedureInventory): Result<string> {
  return guarded(() => inventoryCommitment(captured<ProcedureInventory>(inventory)));
}

function verifyInventory(
  snapshot: CheckedState, inputs: ProcedureInventoryInputs, subject: readonly string[] = [],
): ProcedureInventoryFacts {
  const inventory = inputs.inventory;
  const commitment = inventoryCommitment(inventory);
  ensure(inventory.manifestDigest === snapshot.contentDigest, 'binding_incomplete', [...subject,'inventory','manifest_digest']);
  for (const [field, wire] of [['attempt','attempt'],['executionBoundary','execution_boundary'],['phase','phase']] as const) {
    ensure(inputs[field] === inventory[field], 'binding_incomplete', [...subject,'inventory',wire]);
  }

  const critical = member(member(snapshot.value, 'extensions')!, 'critical');
  ensure(critical && member(critical, NAMESPACE), 'missing_required_field', [...subject, 'extensions', 'critical', NAMESPACE]);
  validateProcedureProfiles(inputs, subject);
  procedureDocumentIdentities(inputs.documents, subject);
  const result = procedure.verify({value: snapshot.value}, {
    import_point: inputs.phase,
    inventory: {
      builds: inventory.builds, instances: inventory.instances,
      manifest_digest: inventory.manifestDigest, attempt: inventory.attempt,
    },
    accepted_profiles: inputs.acceptedProfiles, attempt: inputs.attempt, execution_boundary: inputs.executionBoundary,
    children: inputs.children, documents: Object.fromEntries(Object.entries(inputs.documents).map(([key, value]) => [key, tagged(value)])),
  });
  if (!result.ok) fail(result, subject);
  const [binding, ...checks] = result.v.checks;
  ensure(checks.filter(check => check.surface === 'compatibility').length === inventory.builds.length,
    'invalid_constraint', ['inventory','builds']);
  const instances = checks.filter(check => check.subject[0] === 'instances').map(({subject, detail}) => ({
    id: String(subject[1]), basis: detail.basis, assurance: detail.assurance,
    validity: detail.validity, checked: detail.checked,
  }));
  const children = checks.filter(check => check.subject[0] === 'composition').map(({subject, detail}) => ({
    parentDigest: String(subject[1]), id: String(subject[2]), deploymentDigest: detail.deployment_digest,
  }));
  const facts = {profileDigest: binding!.detail.profile_digest, instances, children,
    builds: inventory.builds, notVerified: [...PROCEDURE_NOT_VERIFIED]};
  return {commitment, manifestDigest: inventory.manifestDigest,
    attempt: inventory.attempt, executionBoundary: inventory.executionBoundary, phase: inventory.phase, facts};
}

/**
 * Verifies a Procedure inventory against a checked Deployment and independently expected context.
 * @since 1.7.0
 */
export function verifyCheckedProcedure(
  deployment: CheckedDeployment, inputs: ProcedureInventoryInputs,
): Result<ProcedureInventoryFacts> {
  return guarded(() => {
    const state = checkedArtifact(deployment);
    ensure(state?.kind === 'deployment', 'invalid_type', ['deployment']);
    return freezeJson(verifyInventory(state, captureProcedure(inputs)) as unknown as JsonValue) as unknown as ProcedureInventoryFacts;
  });
}

/**
 * The operations, observations and recovery profiles required by the host.
 * @since 1.7.0
 */
export interface BindingInputs {
  readonly requiredOperations: readonly string[];
  readonly clock: number;
  readonly timeLimits: TimeLimits;
  readonly recoveryProfiles: Readonly<Record<string, string>>;
  readonly observations: readonly BindingObservation[];
  readonly installedBuilds: InstalledBuilds | null;
  readonly recovery: readonly RecoveryObservation[];
}

function checkBuild(build: BuildIdentity): boolean {
  return isPlainRecord(build) && Object.keys(build).length === 4 &&
    keyIdentifier(build.kind) && keyIdentifier(build.name) && keyIdentifier(build.version) &&
    hasDigest(build.digest) && compatibility.exact(build);
}

function schemaPair(argument: JsonValue, result: JsonValue): boolean {
  return argument === null && result === null ||
    schema.parse(tagged(argument), schema.dialect()).ok && schema.parse(tagged(result), schema.dialect()).ok;
}

function bindingInputsShape(inputs: BindingInputs): void {
  fields(inputs.timeLimits, ['lifecycle','signature','attestation','observation'], ['clock']);
  ensure(Number.isSafeInteger(inputs.clock) && Object.values(inputs.timeLimits).every(safe), 'invalid_type', ['clock']);
  ensure(names(inputs.requiredOperations), 'invalid_type', ['required_operations']);
  ensure(isPlainRecord(inputs.recoveryProfiles), 'invalid_type', ['recovery_profiles']);
  const profiles = Object.entries(inputs.recoveryProfiles);
  ensure(profiles.length <= 128 && profiles.every(([operation, digest]) => keyIdentifier(operation) && hasDigest(digest)),
    'invalid_type', ['recovery_profiles']);
  ensure(Array.isArray(inputs.observations) && inputs.observations.length <= 128, 'invalid_type', ['observations']);
  for (const row of inputs.observations) {
    fields(row, ['deploymentDigest','operation','adapter','observedAt','descriptorDigest','argumentSchema','resultSchema'], ['observations']);
    ensure(hasDigest(row.deploymentDigest) && keyIdentifier(row.operation) && keyIdentifier(row.adapter) &&
      Number.isSafeInteger(row.observedAt) && (row.descriptorDigest === null || hasDigest(row.descriptorDigest)) &&
      schemaPair(row.argumentSchema, row.resultSchema) && (row.argumentSchema !== null || row.descriptorDigest !== null),
      'invalid_type', ['observations']);
  }
  ensure(unique(inputs.observations, 128, row => row.operation), 'duplicate_member', ['observations']);
  ensure(Array.isArray(inputs.recovery) && inputs.recovery.length <= 128, 'invalid_type', ['recovery']);
  for (const row of inputs.recovery) {
    fields(row, ['deploymentDigest','operation','adapter','effectOwnerAdapter','observedAt','build','interfaceDigest','statusLookup']);
    ensure(hasDigest(row.deploymentDigest) && hasDigest(row.interfaceDigest) &&
      [row.operation,row.adapter,row.effectOwnerAdapter].every(keyIdentifier) && Number.isSafeInteger(row.observedAt) &&
      checkBuild(row.build) && ['observed','unsupported','indeterminate'].includes(row.statusLookup), 'invalid_type', ['recovery']);
  }
  ensure(unique(inputs.recovery, 128, row => row.operation), 'duplicate_member', ['recovery']);
  if (inputs.installedBuilds !== null) installedShape(inputs.installedBuilds);
}

function installedShape(installed: InstalledBuilds): void {
  fields(installed, ['deploymentDigest','observedAt','builds'], ['installed_builds']);
  ensure(hasDigest(installed.deploymentDigest) && Number.isSafeInteger(installed.observedAt) &&
    Array.isArray(installed.builds) && installed.builds.length <= 128 && installed.builds.every(checkBuild),
    'invalid_type', ['installed_builds']);
  ensure(unique(installed.builds, 128, row => JSON.stringify([row.kind,row.name])), 'duplicate_member', ['installed_builds','builds']);
}

type Declaration = {kind: string; impact: Impact; capability: Value | null};

function declarations(snapshot: CheckedState): Map<string, Declaration> {
  const groups = new Map<string, Value[]>();
  for (const [rows, nameField] of [
    ['capability_requirements','operation_family'], ['effect_intents','logical_operation'],
  ] as const) {
    const entries = member(snapshot.value, rows) as Extract<Value, {t: 'arr'}>;
    for (const row of entries.v) {
      const name = memberString(row, nameField)!;
      const earlier = groups.get(name) ?? [];
      earlier.push(row);
      groups.set(name, earlier);
    }
  }
  const order = [...groups].sort(([a], [b]) => utf8(a, b));
  return new Map(order.map(([name, rows]) => {
    const kinds = new Set(rows.map(row => memberString(row, 'operation_kind')!));
    ensure(kinds.size === 1, 'binding_incomplete', ['tool_bindings',name,'operation_kind']);
    const declared = rows.map(row => impacts.indexOf(memberString(row, 'impact_class') as Impact));
    return [name, {
      kind: [...kinds][0]!, impact: impacts[Math.max(...declared)]!,
      capability: rows.find(row => member(row, 'operation_family') !== null) ?? null,
    }];
  }));
}

function bindingRelease(dep: CheckedState, bp: CheckedState): BindingFacts['release'] {
  ensure(dep.revision === bp.revision, 'protocol_revision_unsupported', ['protocol_revision']);
  const release = member(dep.value, 'blueprint_release')!;
  const contentDigest = memberString(release, 'content_digest')!;
  const blueprintId = memberString(release, 'blueprint_id')!;
  const releaseNumber = plain(member(release, 'release_number')!) as number;
  ensure(contentDigest === bp.contentDigest, 'deployment_digest_mismatch', []);
  ensure(blueprintId === memberString(bp.value, 'blueprint_id') &&
    releaseNumber === plain(member(bp.value, 'release_number')!), 'binding_incomplete', []);
  return {contentDigest, blueprintId, releaseNumber};
}

function checkObservationFreshness(observation: BindingObservation | null, attested: number, now: number, maxAge: number): void {
  if (observation !== null) {
    ensure(observation.observedAt >= attested && fresh(observation.observedAt, now, maxAge),
      'binding_attestation_stale', ['observations',observation.operation,'observed_at']);
  }
}

function observationBinding(
  observation: BindingObservation | null, dep: CheckedState, declaration: Declaration,
  binding: Pick<OperationBinding, 'operation' | 'adapter' | 'descriptorDigest' | 'schemaDigest' | 'attestedAt'>,
  inputs: BindingInputs,
): OperationBinding['schemaLinkage'] {
  if (observation === null) return 'skipped';
  const subject = ['observations',binding.operation];
  ensure(observation.deploymentDigest === dep.contentDigest, 'digest_mismatch', [...subject,'deployment_digest']);
  ensure(observation.adapter === binding.adapter, 'binding_descriptor_mismatch', [...subject,'adapter']);
  ensure(observation.descriptorDigest === null || observation.descriptorDigest === binding.descriptorDigest,
    'binding_descriptor_mismatch', [...subject,'descriptor_digest']);
  checkObservationFreshness(observation, binding.attestedAt, inputs.clock, inputs.timeLimits.observation);
  if (observation.argumentSchema === null) return 'skipped';

  const argument = tagged(observation.argumentSchema);
  const result = tagged(observation.resultSchema);
  if (declaration.capability !== null) {
    ensure(schema.equal(member(declaration.capability, 'argument_schema')!, argument) &&
      schema.equal(member(declaration.capability, 'result_schema')!, result), 'digest_mismatch', [...subject,'schema_digest']);
  }
  if (dep.revision === 1) return 'undefined_revision_1';

  const digest = digestOf('binding_schema', {
    argument_schema: observation.argumentSchema, result_schema: observation.resultSchema,
  });
  ensure(digest === binding.schemaDigest, 'digest_mismatch', [...subject,'schema_digest']);
  return 'verified';
}

function exactBuild(left: BuildIdentity, right: BuildIdentity): boolean {
  return left.kind === right.kind && left.name === right.name && left.version === right.version && left.digest === right.digest;
}

function verifyRecovery(
  dep: CheckedState, row: Pick<OperationBinding, 'kind' | 'adapter' | 'operation'>,
  observation: RecoveryObservation | null, inputs: BindingInputs, builds: readonly BuildIdentity[],
): RecoveryFacts | null {
  if (row.kind !== 'mutation') return null;
  const owner = member(dep.value, 'effect_owner')!;
  ensure(observation?.statusLookup === 'observed' &&
    memberString(member(owner, 'idempotency')!, 'recovery') === 'authoritative' &&
    observation.adapter === row.adapter && observation.effectOwnerAdapter === memberString(owner, 'adapter_identity') &&
    observation.deploymentDigest === dep.contentDigest && Object.hasOwn(inputs.recoveryProfiles, row.operation) &&
    observation.interfaceDigest === inputs.recoveryProfiles[row.operation] &&
    fresh(observation.observedAt, inputs.clock, inputs.timeLimits.observation) &&
    observation.build.kind === 'adapter' && builds.some(build => exactBuild(build, observation.build)),
    'no_authoritative_recovery', ['recovery',row.operation]);
  return {
    operation: row.operation, observedAt: observation.observedAt, effectOwnerAdapter: observation.effectOwnerAdapter,
    build: observation.build, interfaceDigest: observation.interfaceDigest,
    effectOwnerCheck: 'matched', buildCheck: 'matched',
  };
}

function verifyBindings(dep: CheckedState, bp: CheckedState, inputs: BindingInputs): BindingFacts {
  const release = bindingRelease(dep, bp);
  const defined = declarations(bp);
  const seen = new Map<string, Declaration>();
  const bindings = member(dep.value, 'tool_bindings') as Extract<Value, {t: 'arr'}>;
  for (const row of bindings.v) {
    const name = memberString(row, 'logical_operation')!;
    const declaration = defined.get(name);
    ensure(declaration, 'binding_incomplete', ['tool_bindings',name]);
    seen.set(name, declaration);
  }
  for (const name of [...inputs.requiredOperations].sort(utf8)) {
    ensure(seen.has(name), 'binding_incomplete', ['tool_bindings',name]);
  }
  for (const row of [...inputs.observations].sort((a,b) => utf8(a.operation,b.operation))) {
    ensure(seen.has(row.operation), 'binding_incomplete', ['observations',row.operation]);
  }
  for (const row of [...inputs.recovery].sort((a,b) => utf8(a.operation,b.operation))) {
    ensure(seen.get(row.operation)?.kind === 'mutation', 'binding_incomplete', ['recovery',row.operation]);
  }
  const buildIdentities = plain(member(dep.value, 'build_identities')!) as BuildIdentity[];
  const operations: OperationBinding[] = [];
  const skips: ImportSkip[] = [];

  for (const binding of bindings.v) {
    const operation = memberString(binding, 'logical_operation')!;
    const attestedAt = wireTime(memberString(binding, 'attested_at'), ['tool_bindings',operation,'attested_at']);
    ensure(fresh(attestedAt, inputs.clock, inputs.timeLimits.attestation), 'binding_attestation_stale',
      ['tool_bindings',operation,'attested_at']);
    const identity = {
      operation, attestedAt, adapter: memberString(binding, 'adapter_identity')!,
      descriptorDigest: memberString(binding, 'descriptor_digest')!, schemaDigest: memberString(binding, 'schema_digest')!,
    };
    const observation = inputs.observations.find(row => row.operation === operation) ?? null;
    const recovery = inputs.recovery.find(row => row.operation === operation) ?? null;
    const declaration = seen.get(operation)!;
    const schemaLinkage = observationBinding(observation, dep, declaration, identity, inputs);
    const row = {...identity, observation, schemaLinkage,
      kind: declaration.kind, impact: declaration.impact, selected: inputs.requiredOperations.includes(operation)};
    operations.push({...row, recovery: verifyRecovery(dep, row, recovery, inputs, buildIdentities)});
    const absent = [
      ['descriptor_observation', !observation?.descriptorDigest],
      ['schema_observation', schemaLinkage === 'skipped'],
      ['observation_freshness', observation === null],
    ] as const;
    for (const [kind, skip] of absent) if (skip) skips.push({check: [kind, operation], reason: 'missing_observation'});
  }

  const installed = inputs.installedBuilds;
  if (installed === null) {
    skips.push({check: ['installed_builds','deployment'], reason: 'missing_observation'});
    return {release, operations, installedBuilds: null, skips};
  }
  const installedBuilds = verifyInstalled(dep, installed, inputs.clock, inputs.timeLimits.observation);
  return {release, operations, installedBuilds, skips};
}

function verifyInstalled(
  dep: CheckedState, installed: InstalledBuilds, clock: number, maximumAge: number,
): BuildIdentity[] {
  ensure(installed.deploymentDigest === dep.contentDigest, 'digest_mismatch', ['installed_builds','deployment_digest']);
  ensure(fresh(installed.observedAt, clock, maximumAge), 'binding_attestation_stale', ['installed_builds','observed_at']);
  const matched = compatibility.verify({value: dep.value}, {identities: [...installed.builds]});
  if (!matched.ok) fail(matched);
  ensure(installed.builds.length === matched.checks.length, 'invalid_constraint', ['installed_builds','builds']);
  return [...installed.builds].sort((a,b) => utf8(a.kind,b.kind) || utf8(a.name,b.name));
}

/**
 * Checks the linked release, required operation coverage and supplied observations.
 * @since 1.7.0
 */
export function verifyCheckedBinding(
  deployment: CheckedDeployment, blueprint: CheckedBlueprint, inputs: BindingInputs,
): Result<BindingFacts> {
  return guarded(() => {
    const dep = checkedArtifact(deployment);
    const bp = checkedArtifact(blueprint);
    ensure(dep?.kind === 'deployment' && bp?.kind === 'blueprint', 'invalid_type', []);
    const capturedInputs = captured<BindingInputs>(inputs);
    fields(capturedInputs, ['requiredOperations','clock','timeLimits','recoveryProfiles','observations','installedBuilds','recovery'], ['binding_inputs']);
    bindingInputsShape(capturedInputs);
    return freezeJson(verifyBindings(dep, bp, capturedInputs) as unknown as JsonValue) as unknown as BindingFacts;
  });
}

/**
 * The exact installed build identities compared for one checked Deployment.
 * @since 1.7.0
 */
export interface CompatibilityFacts {
  readonly deploymentDigest: string;
  readonly identities: readonly BuildIdentity[];
}

/**
 * The host's observed build list, clock and maximum observation age.
 * @since 1.7.0
 */
export interface CompatibilityInputs {
  readonly observation: InstalledBuilds;
  readonly clock: number;
  readonly maximumAge: number;
}

/**
 * Compares a checked Deployment with the exact, fresh installed build inventory.
 * @since 1.7.0
 */
export function verifyCheckedCompatibility(deployment: CheckedDeployment, raw: CompatibilityInputs): Result<CompatibilityFacts> {
  return guarded(() => {
    const state = checkedArtifact(deployment);
    ensure(state?.kind === 'deployment', 'invalid_type', ['deployment']);
    const input = captured<CompatibilityInputs>(raw);
    fields(input, ['observation','clock','maximumAge']);
    const {observation, clock, maximumAge} = input;
    installedShape(observation);
    ensure(Number.isSafeInteger(clock) && Number.isSafeInteger(maximumAge) && maximumAge >= 0,
      'invalid_type', ['clock']);
    const identities = verifyInstalled(state, observation, clock, maximumAge);
    return freezeJson({deploymentDigest: state.contentDigest, identities});
  });
}

function bindingInputs(inputs: ImportInputs): BindingInputs {
  const {clock, installedBuilds, recovery, bindingObservations: observations, policy} = inputs;
  const {requiredOperations, timeLimits, recoveryProfiles} = policy;
  return {requiredOperations, timeLimits, recoveryProfiles, clock, installedBuilds, observations, recovery};
}

function sortObject<T>(rows: readonly T[], key: (row: T) => string): T[] {
  return [...rows].sort((a,b) => utf8(key(a), key(b)));
}

function normalizedSupport(posture: StrictSupport): StrictSupport {
  return {...posture, revisions: [...posture.revisions].sort((a,b) => a - b),
    coreFields: [...posture.coreFields].sort(utf8),
    requiredCoreFields: [...posture.requiredCoreFields].sort(utf8),
    requiredExtensions: [...posture.requiredExtensions].sort(utf8),
    eligibility: Object.fromEntries(Object.entries(posture.eligibility).map(([field, rules]) => [
      field, sortObject(rules ?? [], rule => rule.kind),
    ]))};
}

function normalizedSigners(requirement: SignerRequirement): SignerRequirement {
  const {keys, required, additional} = requirement;
  const sorted = [...keys].sort((a,b) => utf8(a.keyId,b.keyId) || Buffer.compare(a.key,b.key));
  return {...requirement, keys: sorted, required: [...required].sort(utf8), additional: [...additional].sort(utf8)};
}

function normalizedPolicy(policy: ImportPolicy): ImportPolicy {
  const hostBounds = {...policy.hostBounds, classification_ceiling: sortClassification(policy.hostBounds.classification_ceiling)};
  return {...policy, hostBounds,
    requiredOperations: [...policy.requiredOperations].sort(utf8),
    skippable: sortObject(policy.skippable, value => JSON.stringify(value)),
    blueprintSigners: normalizedSigners(policy.blueprintSigners),
    deploymentSigners: normalizedSigners(policy.deploymentSigners),
    blueprintSupport: normalizedSupport(policy.blueprintSupport),
    deploymentSupport: normalizedSupport(policy.deploymentSupport),
  };
}

function sortClassification(input: Classification): Classification {
  return {...input, markers: [...input.markers].sort(utf8)};
}

function lifecycleIdentity(snapshot: LifecycleSnapshot): LifecycleSnapshot {
  return {...snapshot, artifacts: sortObject(snapshot.artifacts, artifactLifecycleKey),
    keys: sortObject(snapshot.keys, keyLifecycleKey)};
}

function validateProcedureProfiles(inputs: ProcedureInventoryInputs, subject: readonly string[] = []): void {
  ensure(unique(inputs.acceptedProfiles, 256) && inputs.acceptedProfiles.every(hasDigest),
    'invalid_type', [...subject, 'inputs']);
}

function procedureDocumentIdentities(documents: ProcedureInventoryInputs['documents'], subject: readonly string[] = []) {
  return Object.fromEntries(Object.entries(documents).sort(([a],[b]) => utf8(a,b)).map(([key, value]) => {
    const commitment = procedure.documentCommitment(tagged(value));
    if (!commitment.ok) fail(commitment, subject);
    ensure(commitment.v === key, 'digest_mismatch', [...subject,'procedure','documents']);
    return [key, commitment.v];
  }));
}

function procedureIdentity(inputs: ProcedureInventoryInputs | null) {
  if (inputs === null) return null;
  const {inventory, attempt, executionBoundary, phase} = inputs;
  const commitment = inventoryCommitment(inventory);
  validateProcedureProfiles(inputs);
  const documents = procedureDocumentIdentities(inputs.documents);
  return {
    inventoryCommitment: commitment, attempt, executionBoundary, phase,
    acceptedProfiles: [...inputs.acceptedProfiles].sort(utf8),
    children: inputs.children.map(child => toTagged(hash('artifact_snapshot', Buffer.from(child)))).sort(utf8),
    documents,
  };
}

function scopeIdentity(bp: CheckedState, dep: CheckedState, inputs: ImportInputs): ImportScope {
  const blueprint = normalizeScope(bp);
  const deployment = normalizeScope(dep);
  const procedure = procedureIdentity(inputs.procedure);
  const policy = encode(tagged(wireProjection(normalizedPolicy(inputs.policy))));
  if (!policy.ok) fail(policy);
  const policyDigest = toTagged(hash('import_policy', Buffer.from(policy.v)));
  const installedBuilds = inputs.installedBuilds === null ? null : {
    ...inputs.installedBuilds,
    builds: [...inputs.installedBuilds.builds].sort((a, b) => utf8(a.kind, b.kind) || utf8(a.name, b.name)),
  };
  const normalized = encode(tagged(wireProjection({
    blueprint: {identity: blueprint, bounds: bp.bounds},
    deployment: {identity: deployment, bounds: dep.bounds},
    policyDigest, clock: inputs.clock, installedBuilds, procedure,
    lifecycle: lifecycleIdentity(inputs.lifecycle),
    bindingObservations: sortObject(inputs.bindingObservations, row => row.operation),
    recovery: sortObject(inputs.recovery, row => row.operation),
    acknowledgments: sortObject(inputs.acknowledgments, ack => JSON.stringify(ack.check)),
  })));
  if (!normalized.ok) fail(normalized);
  const childBytes = inputs.procedure?.children.reduce((size, child) => size + Buffer.byteLength(child), 0) ?? 0;
  const documentBytes = Object.values(inputs.procedure?.documents ?? {}).reduce<number>((size, document) => {
    const bytes = encode(tagged(document));
    if (!bytes.ok) fail(bytes);
    return size + Buffer.byteLength(bytes.v);
  }, 0);
  const bytes = bp.byteLength + dep.byteLength + Buffer.byteLength(policy.v) +
    Buffer.byteLength(normalized.v) + childBytes + documentBytes;
  ensure(bytes <= maximumImportBytes, 'ceiling:bytes', ['inputs']);
  const inputDigest = toTagged(hash('import_input', Buffer.from(normalized.v)));
  return {blueprint, deployment, policyDigest, inputDigest};
}

function verifyPins(state: CheckedState, pins: SignerRequirement): readonly VerifiedSignature[] {
  const {signerScope, keys} = pins;
  const signatures = verifyCheckedSignatures(state, {purpose: state.kind, signerScope}, keys);
  if ('ok' in signatures) fail(signatures);
  const found = new Set(signatures.map(signature => signature.keyFingerprint));
  ensure(pins.required.every(key => found.has(key)), 'signature_not_verified', ['signatures']);
  return signatures;
}

function deploymentBounds(snapshot: CheckedState): BoundSet {
  const host = plain(member(snapshot.value, 'host_bounds')!);
  return {...host, classification_ceiling: {ordinal: host.classification_ceiling, markers: []}};
}

function intersectChecked(blueprint: BoundSet, deployment: CheckedState, policy: ImportPolicy): Intersection {
  const result = intersect({blueprint, deployment: deploymentBounds(deployment), host: policy.hostBounds,
    protectedClamp: policy.protectedClamp});
  if (!result.ok) throw new SnapshotError(result.error.code, result.error.subject);
  return result.value;
}

function requireMaximumImpact(snapshot: CheckedState, maximum: Impact): void {
  const rows = [...declarations(snapshot)].sort(([a],[b]) => utf8(a,b));
  for (const [operation, row] of rows) {
    ensure(impacts.indexOf(row.impact) <= impacts.indexOf(maximum),
      'invalid_constraint', ['policy','maximum_impact',operation]);
  }
}

function requireSkips(
  bp: CheckedState, dep: CheckedState, postures: readonly StrictOutcome[], binding: BindingFacts, inputs: ImportInputs,
): void {
  const actual: ImportSkip[] = [];
  for (const state of [bp, dep]) if (state.source === 'encoded_draft') {
    actual.push({check: ['received_bytes', state.kind], reason: 'encoded_draft'});
  }
  for (const posture of postures) {
    for (const fact of posture.extensions) if (fact.disposition !== 'checked') {
      actual.push({check: ['optional_extension', fact.side, fact.namespace],
        reason: fact.disposition === 'retained' ? 'payload_retained' : 'payload_quarantined'});
    }
  }
  actual.push(...binding.skips);
  const skippable = new Set(inputs.policy.skippable.map(key => JSON.stringify(key)));
  for (const {check} of actual) {
    if (skippable.has(JSON.stringify(check))) continue;
    const [kind, first, second] = check;
    if (kind === 'installed_builds') ensure(false, 'compatibility_entry_missing', ['installed_builds']);
    if (kind === 'received_bytes') ensure(false, 'invalid_constraint', [first,'received_bytes']);
    if (kind === 'optional_extension') ensure(false, 'extension_schema_unavailable', [first,'extensions','optional',second]);
    ensure(false, 'binding_incomplete', ['observations',first,kind]);
  }
  const actualAcks = new Set(actual.map(({check, reason}) => JSON.stringify([check,reason])));
  ensure(actualAcks.size === inputs.acknowledgments.length &&
    inputs.acknowledgments.every(({check, reason}) => actualAcks.has(JSON.stringify([check,reason]))),
    'invalid_constraint', ['acknowledgments']);
}

/**
 * Checks received artifacts, required signers, the release rule, lifecycle and binding observations.
 * The host supplies its pins, current clock and exact acknowledgments. Read the scope with
 * importScope and retain it to read evidence and check a call. Authorization stays separate.
 * @since 1.7.0
 */
export function strictImport(blueprint: CheckedBlueprint, deployment: CheckedDeployment, input: ImportInputs): Result<CheckedImport> {
  return guarded(() => {
    const inputs = captureInputs(input);
    const policy = inputs.policy;
    const bindingInput = bindingInputs(inputs);
    const bp = checkedArtifact(blueprint);
    const dep = checkedArtifact(deployment);
    ensure(bp?.kind === 'blueprint', 'invalid_type', ['blueprint']);
    ensure(dep?.kind === 'deployment', 'invalid_type', ['deployment']);
    const scope = scopeIdentity(bp, dep, inputs);
    const signatures = [
      ...sideCheck('blueprint', () => verifyPins(bp, policy.blueprintSigners)),
      ...sideCheck('deployment', () => verifyPins(dep, policy.deploymentSigners)),
    ];
    const lifecycle = verifyLifecycle(bp, dep, policy, signatures, inputs.lifecycle, inputs.clock);
    const release = verifyRelease(bp, policy);
    const bpPosture = sideCheck('blueprint', () => negotiateSnapshot(bp, policy.blueprintSupport, null));
    const depPosture = sideCheck('deployment', () => negotiateSnapshot(dep, policy.deploymentSupport, inputs.procedure));
    const postures = [bpPosture, depPosture];
    const binding = verifyBindings(dep, bp, bindingInput);
    const bounds = intersectChecked(lift({value: bp.value}) as BoundSet, dep, policy);
    requireMaximumImpact(bp, policy.maximumImpact);
    requireSkips(bp, dep, postures, binding, inputs);
    const evidence: ImportEvidence = {
      scope, signatures, negotiation: postures, release, binding, procedure: depPosture.procedure, bounds,
      lifecycle, acknowledgments: sortObject(inputs.acknowledgments, ack => JSON.stringify(ack.check)),
      notVerified: [...hostOwned],
    };
    freezeJson(evidence as unknown as JsonValue);
    const handle = Object.freeze({}) as CheckedImport;
    imports.set(handle, {blueprint: bp, deployment: dep, inputs, evidence});
    return handle;
  });
}

/**
 * Reads the scope of an import issued by this verifier.
 * @since 1.7.0
 */
export function importScope(checked: CheckedImport): Result<ImportScope> {
  return guarded(() => {
    const state = imports.get(checked);
    ensure(state, 'digest_mismatch', ['scope']);
    return state.evidence.scope;
  });
}

function open(checked: CheckedImport, scope: ImportScope): ImportState {
  const state = imports.get(checked);
  ensure(state && sameScope(state.evidence.scope, captured<ImportScope>(scope)), 'digest_mismatch', ['scope']);
  return state;
}

/**
 * Reads comparison evidence only when the independent host scope matches.
 * @since 1.7.0
 */
export function importEvidence(checked: CheckedImport, scope: ImportScope): Result<ImportEvidence> {
  return guarded(() => open(checked, scope).evidence);
}

/**
 * The retained scope, current clock and current lifecycle snapshot supplied for a check.
 * @since 1.7.0
 */
export interface CallContext {
  readonly scope: ImportScope;
  readonly clock: number;
  readonly lifecycle: LifecycleSnapshot;
}

interface CallInput {
  readonly id: string;
  readonly blueprintDigest: string;
  readonly deploymentDigest: string;
  readonly operation: string;
  readonly kind: string;
  readonly adapter: string;
  readonly descriptorDigest: string;
  readonly schemaDigest: string;
  readonly impact: Impact;
  readonly maximumImpact: Impact;
  readonly classification: Classification;
  readonly classificationCeiling: Classification;
  readonly disclosureCeiling: Disclosure;
  readonly argumentBytes: Uint8Array;
  readonly effectOwnerAdapter: string | null;
  readonly recoveryInterfaceDigest: string | null;
  readonly attempt: string | null;
  readonly executionBoundary: string | null;
}

/**
 * One proposed or returned call with exact operation, artifact and adapter identities.
 * @since 1.7.0
 */
export type Call = CallInput & (
  | {readonly phase: 'before_send'; readonly resultBytes: null; readonly resultClassification: null; readonly expectedCommitment: null}
  | {readonly phase: 'returned'; readonly resultBytes: Uint8Array; readonly resultClassification: Classification; readonly expectedCommitment: string}
);

/**
 * The compared call identities, effective bounds and commitment. Authorization stays separate.
 * @since 1.7.0
 */
export interface CallFacts {
  readonly phase: Phase;
  readonly operation: string;
  readonly maximumImpact: Impact;
  readonly bounds: BoundSet;
  readonly argumentDigest: string;
  readonly commitment: string;
  readonly resultDigest: string | null;
  readonly limitations: readonly string[];
  readonly recovery: RecoveryFacts | null;
}

function openCurrent(checked: CheckedImport, raw: CallContext): {state: ImportState; clock: number} {
  const context = captured<CallContext>(raw);
  fields(context, ['scope','clock','lifecycle'], ['context']);
  const state = open(checked, context.scope);
  ensure(Number.isSafeInteger(context.clock) && context.clock >= state.inputs.clock, 'lifecycle_state_invalid', ['clock']);
  validateLifecycle(context.lifecycle);
  ensure(context.lifecycle.observedAt >= state.inputs.lifecycle.observedAt,
    'lifecycle_state_invalid', ['lifecycle','observed_at']);
  verifyLifecycle(state.blueprint, state.deployment, state.inputs.policy, state.evidence.signatures,
    context.lifecycle, context.clock);
  return {state, clock: context.clock};
}

function freshOperation(operation: OperationBinding, clock: number, limits: TimeLimits): void {
  ensure(fresh(operation.attestedAt, clock, limits.attestation), 'binding_attestation_stale',
    ['tool_bindings',operation.operation,'attested_at']);
  checkObservationFreshness(operation.observation, operation.attestedAt, clock, limits.observation);
  if (operation.recovery !== null) {
    ensure(fresh(operation.recovery.observedAt, clock, limits.observation), 'no_authoritative_recovery',
      ['recovery',operation.operation]);
  }
}

function freshBuilds(state: ImportState, clock: number): void {
  const installed = state.inputs.installedBuilds;
  ensure(installed === null || fresh(installed.observedAt, clock, state.inputs.policy.timeLimits.observation),
    'binding_attestation_stale', ['installed_builds','observed_at']);
}

function allFresh(state: ImportState, clock: number): void {
  for (const operation of state.evidence.binding.operations) freshOperation(operation, clock, state.inputs.policy.timeLimits);
  freshBuilds(state, clock);
}

function validClassification(value: Classification): boolean {
  fields(value, ['ordinal','markers'], ['call']);
  return classification.includes(value.ordinal) && unique(value.markers, 2) &&
    value.markers.every(marker => marker === 'pci' || marker === 'phi');
}

function captureCall(input: Call): Call {
  const {argumentBytes, resultBytes, ...other} = dataFields(input, [
    'phase','id','blueprintDigest','deploymentDigest','operation','kind','adapter','descriptorDigest','schemaDigest',
    'impact','maximumImpact','classification','classificationCeiling','disclosureCeiling','argumentBytes','resultBytes',
    'resultClassification','expectedCommitment','effectOwnerAdapter','recoveryInterfaceDigest','attempt','executionBoundary',
  ], ['call']);
  const fields = captured<Omit<Call, 'argumentBytes' | 'resultBytes'>>(other);
  ensure([fields.id,fields.operation,fields.kind,fields.adapter].every(keyIdentifier) &&
    [fields.blueprintDigest,fields.deploymentDigest,fields.descriptorDigest,fields.schemaDigest].every(hasDigest) &&
    validClassification(fields.classification) && validClassification(fields.classificationCeiling) &&
    impacts.includes(fields.impact) && impacts.includes(fields.maximumImpact) && disclosures.includes(fields.disclosureCeiling) &&
    types.isUint8Array(argumentBytes), 'invalid_type', ['call']);
  if (fields.phase === 'before_send') {
    ensure(resultBytes === null && fields.resultClassification === null && fields.expectedCommitment === null,
      'invalid_type', ['call']);
    return {...fields, phase: 'before_send', argumentBytes, resultBytes: null,
      resultClassification: null, expectedCommitment: null};
  }
  ensure(fields.phase === 'returned' && types.isUint8Array(resultBytes) && fields.resultClassification !== null &&
    validClassification(fields.resultClassification) && fields.expectedCommitment !== null && hasDigest(fields.expectedCommitment),
    'invalid_type', ['call']);
  return {...fields, phase: 'returned', argumentBytes, resultBytes,
    resultClassification: fields.resultClassification, expectedCommitment: fields.expectedCommitment};
}

function callIdentities(state: ImportState, operation: OperationBinding, call: Call): void {
  for (const [presented, expected, subject] of [
    [call.blueprintDigest,state.blueprint.contentDigest,'blueprint_digest'],
    [call.deploymentDigest,state.deployment.contentDigest,'deployment_digest'],
    [call.schemaDigest,operation.schemaDigest,'schema_digest'],
  ]) ensure(presented === expected, 'digest_mismatch', ['call',subject!]);
  ensure(call.kind === operation.kind, 'binding_incomplete', ['call','kind']);
  ensure(call.adapter === operation.adapter, 'binding_descriptor_mismatch', ['call','adapter']);
  ensure(call.descriptorDigest === operation.descriptorDigest, 'binding_descriptor_mismatch', ['call','descriptor_digest']);
  const recovery = operation.recovery;
  if (recovery === null) {
    ensure(call.effectOwnerAdapter === null && call.recoveryInterfaceDigest === null, 'invalid_type', ['call','recovery']);
  } else {
    ensure(call.effectOwnerAdapter === recovery.effectOwnerAdapter && call.recoveryInterfaceDigest === recovery.interfaceDigest,
      'no_authoritative_recovery', ['call','recovery']);
  }
  const procedure = state.evidence.procedure;
  const matching = procedure === null ? call.attempt === null && call.executionBoundary === null :
    call.phase === procedure.phase && call.attempt === procedure.attempt && call.executionBoundary === procedure.executionBoundary;
  ensure(matching, 'binding_incomplete', ['call','procedure']);
}

function callSchemas(state: ImportState, operation: OperationBinding, capability: Value | null): [Value, Value, string[]] {
  const rev1 = state.deployment.revision === 1;
  ensure(!rev1 || capability !== null, 'binding_incomplete', ['call','operation','adapter_schema_linkage_undefined_revision_1']);
  ensure(operation.observation?.descriptorDigest != null && operation.schemaLinkage !== 'skipped',
    'binding_incomplete', ['call','observations',operation.operation]);
  if (rev1) return [member(capability!, 'argument_schema')!, member(capability!, 'result_schema')!,
    ['adapter schema linkage undefined under revision 1']];
  return [tagged(operation.observation.argumentSchema), tagged(operation.observation.resultSchema), []];
}

function callBounds(state: ImportState, operation: OperationBinding, capability: Value | null, call: Call) {
  const policy = state.inputs.policy;
  const maximumImpact = impacts[Math.min(impacts.indexOf(policy.maximumImpact), impacts.indexOf(call.maximumImpact))]!;
  ensure(impacts.indexOf(operation.impact) <= impacts.indexOf(call.impact) &&
    impacts.indexOf(call.impact) <= impacts.indexOf(maximumImpact), 'invalid_constraint', ['call','impact']);

  const root = memberString(state.blueprint.value, 'classification_ceiling') as Classification['ordinal'];
  const capabilityCeiling = capability === null ? root : memberString(capability, 'classification_ceiling') as Classification['ordinal'];
  const ordinal = classification[Math.min(classification.indexOf(root), classification.indexOf(capabilityCeiling))]!;
  const need = capability === null ? {} : plain(capability);
  const blueprint = {...lift({value: state.blueprint.value}), classification_ceiling: {ordinal, markers: []},
    effect_impact_ceiling: call.impact, approval_trait: need.approval_trait ?? 'none', authority_trait: need.authority_trait ?? 'none'};
  const {effective} = intersectChecked(blueprint as BoundSet, state.deployment, policy);
  const ceiling = effective.classification_ceiling!;
  const callOrdinal = classification[Math.min(classification.indexOf(ceiling.ordinal),
    classification.indexOf(call.classificationCeiling.ordinal))]!;
  const markers = [...new Set([...ceiling.markers, ...call.classificationCeiling.markers,
    ...call.classification.markers, ...(call.resultClassification?.markers ?? [])])].sort(utf8);
  const disclosure_ceiling = disclosures[Math.min(disclosures.indexOf(effective.disclosure_ceiling!),
    disclosures.indexOf(call.disclosureCeiling))]!;
  ensure(classification.indexOf(call.classification.ordinal) <= classification.indexOf(callOrdinal),
    'invalid_constraint', ['arguments','classification']);
  if (call.resultClassification !== null) {
    ensure(classification.indexOf(call.resultClassification.ordinal) <= classification.indexOf(callOrdinal),
      'invalid_constraint', ['result','classification']);
  }
  return {maximumImpact, values: {...effective, disclosure_ceiling,
    classification_ceiling: {ordinal: callOrdinal, markers}}};
}

function instance(input: Uint8Array, document: Value, subject: string[]): Uint8Array {
  let bytes: Uint8Array;
  try {
    bytes = ownedBytes(input, 5_000_000);
  } catch (error) {
    if (error instanceof SnapshotError) throw new SnapshotError(error.message, subject);
    throw error;
  }
  const decoded = decode(Buffer.from(bytes));
  if (!decoded.ok) fail(decoded, subject);
  const valid = schema.validateInstance(document, decoded.v, schema.dialect());
  if (!valid.ok) fail(valid, subject);
  return bytes;
}

function callCommitment(state: ImportState, call: Call, argumentDigest: string): string {
  const {phase: _phase, argumentBytes: _arguments, resultBytes: _result, resultClassification: _actual,
    expectedCommitment: _expected, ...input} = call;
  const scope = state.evidence.scope;
  return digestOf('call_input', wireProjection({
    blueprintSnapshotDigest: scope.blueprint.snapshotDigest, deploymentSnapshotDigest: scope.deployment.snapshotDigest,
    policyDigest: scope.policyDigest, call: {...input, argumentDigest,
      classification: sortClassification(input.classification),
      classificationCeiling: sortClassification(input.classificationCeiling)},
  }));
}

/**
 * Checks one proposed or returned call against its checked import.
 * Supply the current clock and lifecycle, and retain the pre-send commitment for the returned check.
 * Authorization stays separate.
 * @since 1.7.0
 */
export function checkCall(checked: CheckedImport, context: CallContext, raw: Call): Result<CallFacts> {
  return guarded(() => {
    const {state, clock} = openCurrent(checked, context);
    const call = captureCall(raw);
    const operation = state.evidence.binding.operations.find(row => row.selected && row.operation === call.operation);
    ensure(operation, 'binding_incomplete', ['call','operation']);
    freshOperation(operation, clock, state.inputs.policy.timeLimits);
    freshBuilds(state, clock);
    const capability = declarations(state.blueprint).get(call.operation)!.capability;
    const [argument, result, limitations] = callSchemas(state, operation, capability);
    callIdentities(state, operation, call);
    const {maximumImpact, values: bounds} = callBounds(state, operation, capability, call);
    const argumentBytes = instance(call.argumentBytes, argument, ['arguments']);
    const argumentDigest = toTagged(hash('call_argument', Buffer.from(argumentBytes)));
    const commitment = callCommitment(state, call, argumentDigest);
    let resultDigest: string | null = null;
    if (call.phase === 'returned') {
      ensure(call.expectedCommitment === commitment, 'digest_mismatch', ['call','expected_commitment']);
      const resultBytes = instance(call.resultBytes, result, ['result']);
      resultDigest = toTagged(hash('call_result', Buffer.from(resultBytes)));
    }
    const facts: CallFacts = {phase: call.phase, operation: call.operation, maximumImpact, bounds, commitment,
      argumentDigest, resultDigest,
      limitations, recovery: operation.recovery};
    freezeJson(facts as unknown as JsonValue);
    return facts;
  });
}

/**
 * The host's current values for the six structural run limits.
 * @since 1.7.0
 */
export interface RunUse {
  readonly attempts: number;
  readonly concurrency: number;
  readonly children: number;
  readonly descendants: number;
  readonly depth: number;
  readonly elapsedMs: number;
}

/**
 * One proposed step and the elapsed time the host supplies for it.
 * @since 1.7.0
 */
export interface RunStep {
  readonly kind: 'attempt' | 'child' | 'child_attempt';
  readonly elapsedMs: number;
}

/**
 * The observed, proposed and limiting values for one structural check.
 * @since 1.7.0
 */
export interface RunFacts {
  readonly observed: RunUse;
  readonly projected: RunUse;
  readonly limits: RunUse;
}

const runDimensions = [
  ['attempts','max_attempts'],['concurrency','max_concurrency'],['children','max_fan_out'],
  ['descendants','max_descendants'],['depth','max_depth'],['elapsedMs','max_elapsed_ms'],
] as const;

/**
 * Compares one proposed step's six structural dimensions with the imported limits.
 * The host supplies and stores current usage.
 * @since 1.7.0
 */
export function checkRunLimits(checked: CheckedImport, context: CallContext, observed: RunUse, step: RunStep): Result<RunFacts> {
  return guarded(() => {
    const {state, clock} = openCurrent(checked, context);
    allFresh(state, clock);
    const use = captured<RunUse>(observed);
    const proposal = captured<RunStep>(step);
    fields(use, runDimensions.map(([field]) => field));
    fields(proposal, ['kind','elapsedMs']);
    ensure(Object.values(use).every(safe) && safe(proposal.elapsedMs) &&
      ['attempt','child','child_attempt'].includes(proposal.kind), 'bound_value_invalid', ['run']);
    ensure(use.children <= use.descendants, 'invalid_constraint', ['run','children']);
    ensure(proposal.elapsedMs >= use.elapsedMs, 'invalid_constraint', ['run','elapsed_ms']);
    const child = proposal.kind === 'attempt' ? 0 : 1;
    const attempts = proposal.kind === 'child' ? 0 : 1;
    const projected: RunUse = {attempts: use.attempts + attempts, concurrency: use.concurrency + 1,
      children: use.children + child, descendants: use.descendants + child,
      depth: use.depth + child, elapsedMs: proposal.elapsedMs};
    const bounds = state.evidence.bounds.effective;
    const limits = Object.fromEntries(runDimensions.map(([field,bound]) => [field,bounds[bound]])) as unknown as RunUse;
    for (const [field] of runDimensions) ensure(projected[field] <= limits[field], 'invalid_constraint',
      ['run',field === 'elapsedMs' ? 'elapsed_ms' : field]);
    return Object.freeze({observed: Object.freeze(use), projected: Object.freeze(projected), limits: Object.freeze(limits)});
  });
}

/**
 * The selected model role and declared maxima for one call.
 * @since 1.7.0
 */
export interface ModelCall {
  readonly modelRole: string;
  readonly maxTokens: number;
  readonly maxCost: Cost;
}

/**
 * The compared model role and per-call maxima for a checked Deployment.
 * @since 1.7.0
 */
export interface ModelCallFacts {
  readonly deploymentDigest: string;
  readonly declared: ModelCall;
  readonly limits: ModelCall;
}

/**
 * Compares one model call's declared maxima with the revision 2 model policy.
 * The limits apply to one call. The verifier keeps no count or sum across calls.
 * @since 1.7.0
 */
export function checkModelCall(checked: CheckedImport, context: CallContext, input: ModelCall): Result<ModelCallFacts> {
  return guarded(() => {
    const {state, clock} = openCurrent(checked, context);
    allFresh(state, clock);
    ensure(state.deployment.revision === 2, 'protocol_revision_unsupported', ['model_policy']);
    const call = captured<ModelCall>(input);
    fields(call, ['modelRole','maxTokens','maxCost']);
    dataFields(call.maxCost, ['amount','currency'], ['model_policy'], 'bound_value_invalid');
    ensure(keyIdentifier(call.modelRole) && safe(call.maxTokens) && call.maxTokens > 0 && safe(call.maxCost.amount) &&
      typeof call.maxCost.currency === 'string' && call.maxCost.currency.length === 3 &&
      /^[A-Z]{3}$/.test(call.maxCost.currency), 'bound_value_invalid', ['model_policy']);
    const policy = plain(member(state.deployment.value, 'model_policy')!);
    ensure(policy.allowed_model_roles.includes(call.modelRole), 'invalid_constraint', ['model_policy','model_role']);
    ensure(call.maxCost.currency === policy.max_cost.currency, 'bound_unit_mismatch', ['model_policy','max_cost','currency']);
    ensure(call.maxTokens <= policy.max_tokens, 'invalid_constraint', ['model_policy','max_tokens']);
    ensure(call.maxCost.amount <= policy.max_cost.amount, 'invalid_constraint', ['model_policy','max_cost']);
    const facts: ModelCallFacts = {deploymentDigest: state.deployment.contentDigest, declared: call,
      limits: {modelRole: call.modelRole, maxTokens: policy.max_tokens, maxCost: policy.max_cost}};
    freezeJson(facts as unknown as JsonValue);
    return facts;
  });
}
