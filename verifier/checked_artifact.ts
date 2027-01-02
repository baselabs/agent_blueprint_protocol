// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { types } from 'node:util';
import { coerce, type Bounds as Profile } from './bounds.ts';
import { encode } from './canonical.ts';
import { hash, toTagged } from './digest.ts';
import { member, memberString } from './corpus.ts';
import { plain, snapshotJson, SnapshotError } from './plain.ts';
import type { Value } from './value.ts';
import type { Bounds, DecodeOptions, JsonValue, PublicKey, Result, KnownSignaturePurpose } from './facade.ts';
import type { ErrorCode } from './errors.ts';
import * as bp from './blueprint.ts';
import * as dep from './deployment.ts';
import * as sig from './signature.ts';

type Failure = {ok: false; e: string; subject?: (string | number)[]};

export function guarded<T>(check: () => T | Failure): Result<T> {
  try {
    const result = check();
    if (result && typeof result === 'object' && 'ok' in result && result.ok === false) {
      const failure = result as Failure;
      return {ok: false, error: {code: failure.e as ErrorCode, subject: failure.subject ?? []}};
    }
    return {ok: true, value: result as T};
  } catch (error) {
    return {ok: false, error: {code: error instanceof SnapshotError ? error.message as ErrorCode : 'invalid_type', subject: error instanceof SnapshotError ? error.subject : []}};
  }
}

export type ArtifactKind = 'blueprint' | 'deployment';
type ArtifactSource = 'received_bytes' | 'encoded_draft';
declare const draftType: unique symbol;
declare const checkedType: unique symbol;

interface ArtifactDraft<K extends ArtifactKind> {readonly [draftType]: K}
interface CheckedArtifact<K extends ArtifactKind> {readonly [checkedType]: K}

/**
 * Encodable producer data for a Blueprint.
 * @since 1.7.0
 */
export type BlueprintDraft = ArtifactDraft<'blueprint'>;
/**
 * Encodable producer data for a Deployment.
 * @since 1.7.0
 */
export type DeploymentDraft = ArtifactDraft<'deployment'>;
/**
 * A checked Blueprint with private byte snapshot state.
 * @since 1.7.0
 */
export type CheckedBlueprint = CheckedArtifact<'blueprint'>;
/**
 * A checked Deployment with private byte snapshot state.
 * @since 1.7.0
 */
export type CheckedDeployment = CheckedArtifact<'deployment'>;
/**
 * A read-only artifact snapshot. Each read supplies a new byte array.
 * @since 1.7.0
 */
export interface ArtifactSnapshot<K extends ArtifactKind = ArtifactKind> {
  readonly kind: K;
  readonly revision: 1 | 2;
  readonly source: ArtifactSource;
  readonly contentDigest: string;
  readonly snapshotDigest: string;
  readonly bytes: Uint8Array;
  readonly bounds: Readonly<Required<Bounds>>;
  readonly value: Readonly<Record<string, JsonValue>>;
}

export interface CheckedState {
  readonly kind: ArtifactKind;
  readonly revision: 1 | 2;
  readonly source: ArtifactSource;
  readonly contentDigest: string;
  readonly snapshotDigest: string;
  readonly byteLength: number;
  readonly bounds: Profile;
  readonly value: Value;
}

const drafts = new WeakMap<object, {kind: ArtifactKind; value: Value}>();
const checkedArtifacts = new WeakMap<object, {bytes: Buffer; state: CheckedState}>();

export function checkedArtifact(artifact: CheckedBlueprint | CheckedDeployment): CheckedState | undefined {
  return checkedArtifacts.get(artifact)?.state;
}

/**
 * The expected artifact purpose and independent signer scope.
 * @since 1.7.0
 */
export interface SignatureTarget {
  readonly purpose: ArtifactKind;
  readonly signerScope: string;
}

/**
 * An Ed25519 key pinned to one artifact purpose and signer scope.
 * @since 1.7.0
 */
export interface ScopedKey extends PublicKey, SignatureTarget {}

/**
 * Parsed signature attributes, without any verification claim.
 * @since 1.7.0
 */
export interface ParsedSignature {
  readonly algorithm: 'Ed25519';
  readonly contentDigest: string;
  readonly createdAt: string;
  readonly keyId: string;
  readonly purpose: KnownSignaturePurpose;
}

/**
 * A signature verified for one exact artifact and signer scope.
 * @since 1.7.0
 */
export interface VerifiedSignature {
  readonly attributes: ParsedSignature;
  readonly snapshotDigest: string;
  readonly signerScope: string;
  readonly keyFingerprint: string;
}


function profile(bounds: Bounds): Profile {
  const captured = snapshotJson(bounds);
  if (!captured.ok) throw new SnapshotError(captured.e);
  const result = coerce(plain(captured.v));
  if (!result.ok) throw new SnapshotError(result.e);
  return result.v;
}

function decodeProfile(options: DecodeOptions): Profile {
  if (!isPlainRecord(options)) throw new SnapshotError('invalid_type');
  if (Reflect.ownKeys(options).length === 0) return profile({});
  const {bounds} = dataFields(options, ['bounds']);
  return profile(bounds === undefined ? {} : bounds as Bounds);
}

const byteView = Object.getPrototypeOf(Uint8Array.prototype);

export function ownedBytes(input: Uint8Array | string, limit: number): Uint8Array {
  if (typeof input === 'string') {
    if (Buffer.byteLength(input) > limit) throw new SnapshotError('ceiling:bytes');
    const copy = Buffer.from(input);
    if (copy.toString('utf8') !== input) throw new SnapshotError('invalid_encoding');
    return copy;
  }
  if (!types.isUint8Array(input)) throw new SnapshotError('invalid_type');

  const backing = Object.getOwnPropertyDescriptor(byteView, 'buffer')!.get!.call(input);
  if (types.isSharedArrayBuffer(backing)) throw new SnapshotError('invalid_type');
  const size = Object.getOwnPropertyDescriptor(byteView, 'byteLength')!.get!.call(input);
  if (size > limit) throw new SnapshotError('ceiling:bytes');
  const offset = Object.getOwnPropertyDescriptor(byteView, 'byteOffset')!.get!.call(input);
  return Buffer.from(new Uint8Array(backing, offset, size));
}

function draft<K extends ArtifactKind>(kind: K, input: JsonValue, bounds: Bounds): Result<ArtifactDraft<K>> {
  return guarded<ArtifactDraft<K>>(() => {
    const snapshot = snapshotJson(input, profile(bounds));
    if (!snapshot.ok) return snapshot;
    const artifact = (kind === 'blueprint' ? bp : dep).fromValue(snapshot.v);
    if (!artifact.ok) return artifact;
    const handle = Object.freeze({});
    drafts.set(handle, {kind, value: artifact.v.value});
    return handle as ArtifactDraft<K>;
  });
}

/**
 * Creates a bounded Blueprint draft for encoding and checking.
 * @since 1.7.0
 */
export function draftBlueprint(value: JsonValue, bounds: Bounds = {}): Result<BlueprintDraft> {
  return draft('blueprint', value, bounds);
}

/**
 * Creates a bounded Deployment draft for encoding and checking.
 * @since 1.7.0
 */
export function draftDeployment(value: JsonValue, bounds: Bounds = {}): Result<DeploymentDraft> {
  return draft('deployment', value, bounds);
}

/**
 * Encodes a draft under the supplied parse limits.
 * @since 1.7.0
 */
export function canonicalDraftBytes(draft: BlueprintDraft | DeploymentDraft, bounds: Bounds = {}): Result<Uint8Array> {
  return guarded<Uint8Array>(() => {
    const state = drafts.get(draft);
    if (!state) return {ok: false, e: 'invalid_type'};
    const encoded = encode(state.value, profile(bounds));
    return encoded.ok ? Buffer.from(encoded.v) : encoded;
  });
}

function issueChecked<K extends ArtifactKind>(kind: K, input: Uint8Array, bounds: Profile, source: ArtifactSource): CheckedArtifact<K> | Failure {
  const bytes = Buffer.from(input.buffer, input.byteOffset, input.byteLength);
  const artifact = (kind === 'blueprint' ? bp : dep).decode(bytes, bounds);
  if (!artifact.ok) return artifact;
  const value = artifact.v.value;
  if (value.t !== 'obj') return {ok: false, e: 'invalid_type'};
  const fields = new Map(value.v);
  const revision = fields.get('protocol_revision');
  if (revision?.t !== 'int' || (revision.v !== 1 && revision.v !== 2)) {
    return {ok: false, e: 'protocol_revision_unsupported', subject: ['protocol_revision']};
  }
  const digest = fields.get(kind === 'blueprint' ? 'content_digest' : 'deployment_digest');
  if (digest?.t !== 'str') return {ok: false, e: 'invalid_type'};

  const handle = Object.freeze({});
  freezeJson(value as unknown as JsonValue);
  const state: CheckedState = Object.freeze({
    kind, bounds: Object.freeze(bounds), source, value, revision: revision.v, contentDigest: digest.v,
    snapshotDigest: toTagged(hash('artifact_snapshot', bytes)), byteLength: bytes.length,
  });
  checkedArtifacts.set(handle, {bytes, state});
  return handle as CheckedArtifact<K>;
}

/**
 * Checks and retains the exact received Blueprint bytes.
 * @since 1.7.0
 */
export function decodeCheckedBlueprint(input: Uint8Array | string, options: DecodeOptions = {}): Result<CheckedBlueprint> {
  return guarded(() => {
    const bounds = decodeProfile(options);
    return issueChecked('blueprint', ownedBytes(input, bounds.bytes), bounds, 'received_bytes');
  });
}

/**
 * Checks and retains the exact received Deployment bytes.
 * @since 1.7.0
 */
export function decodeCheckedDeployment(input: Uint8Array | string, options: DecodeOptions = {}): Result<CheckedDeployment> {
  return guarded(() => {
    const bounds = decodeProfile(options);
    return issueChecked('deployment', ownedBytes(input, bounds.bytes), bounds, 'received_bytes');
  });
}

function checkDraft<K extends ArtifactKind>(kind: K, draft: ArtifactDraft<K>, limits: Bounds): Result<CheckedArtifact<K>> {
  return guarded<CheckedArtifact<K>>(() => {
    const state = drafts.get(draft);
    if (state?.kind !== kind) return {ok: false, e: 'invalid_type'};
    const bounds = profile(limits);
    const encoded = encode(state.value, bounds);
    return encoded.ok ? issueChecked(kind, Buffer.from(encoded.v), bounds, 'encoded_draft') : encoded;
  });
}

/**
 * Checks canonical Blueprint bytes encoded from a draft.
 * @since 1.7.0
 */
export function checkBlueprint(draft: BlueprintDraft, limits: Bounds = {}): Result<CheckedBlueprint> {
  return checkDraft('blueprint', draft, limits);
}

/**
 * Checks canonical Deployment bytes encoded from a draft.
 * @since 1.7.0
 */
export function checkDeployment(draft: DeploymentDraft, limits: Bounds = {}): Result<CheckedDeployment> {
  return checkDraft('deployment', draft, limits);
}

export function freezeJson<T extends JsonValue>(value: T): T {
  if (value !== null && typeof value === 'object') {
    for (const child of Object.values(value)) freezeJson(child);
    Object.freeze(value);
  }
  return value;
}

function snapshot<K extends ArtifactKind>(kind: K, artifact: CheckedArtifact<K>): Result<ArtifactSnapshot<K>> {
  return guarded<ArtifactSnapshot<K>>(() => {
    const snapshot = checkedArtifacts.get(artifact);
    if (snapshot?.state.kind !== kind) return {ok: false, e: 'invalid_type'};
    const {revision, source, contentDigest, snapshotDigest, bounds, value} = snapshot.state;
    return Object.freeze({
      kind, revision, source, contentDigest, snapshotDigest, bounds,
      bytes: Uint8Array.from(snapshot.bytes),
      value: freezeJson(plain(value)) as Readonly<Record<string, JsonValue>>,
    });
  });
}

/**
 * Reads the checked Blueprint identities and returns a copy of the bytes.
 * @since 1.7.0
 */
export function blueprintSnapshot(artifact: CheckedBlueprint): Result<ArtifactSnapshot<'blueprint'>> {
  return snapshot('blueprint', artifact);
}

/**
 * Reads the checked Deployment identities and returns a copy of the bytes.
 * @since 1.7.0
 */
export function deploymentSnapshot(artifact: CheckedDeployment): Result<ArtifactSnapshot<'deployment'>> {
  return snapshot('deployment', artifact);
}


export function isPlainRecord(value: unknown): value is Record<string, unknown> {
  if (value === null || typeof value !== 'object' || types.isProxy(value)) return false;
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

export function dataFields(
  value: unknown, names: readonly string[], subject: readonly (string | number)[] = [],
  code: ErrorCode = 'invalid_type',
): Record<string, unknown> {
  if (!isPlainRecord(value) || Reflect.ownKeys(value).length !== names.length) {
    throw new SnapshotError(code, subject);
  }
  return Object.fromEntries(names.map(name => {
    const field = Object.getOwnPropertyDescriptor(value, name);
    if (!field?.enumerable || !Object.hasOwn(field, 'value')) throw new SnapshotError(code, subject);
    return [name, field.value];
  }));
}

export function keyIdentifier(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && Buffer.byteLength(value) <= 512 &&
    Buffer.from(value).toString('utf8') === value;
}

const publicKeyFields = ['algorithm', 'keyId', 'key'];
const scopedKeyFields = [...publicKeyFields, 'purpose', 'signerScope'];

function publicKey(fields: Record<string, unknown>): PublicKey {
  const {algorithm, keyId, key} = fields;
  const length = Object.getOwnPropertyDescriptor(byteView, 'byteLength')!.get!;
  if (algorithm !== 'ed25519' || !keyIdentifier(keyId) || !types.isUint8Array(key) || length.call(key) !== 32) {
    throw new SnapshotError('invalid_type');
  }
  return {algorithm, keyId, key: ownedBytes(key, 32)};
}

function scopedKey(input: unknown): ScopedKey {
  const fields = dataFields(input, scopedKeyFields);
  const {purpose, signerScope} = fields;
  if ((purpose !== 'blueprint' && purpose !== 'deployment') || !keyIdentifier(signerScope)) {
    throw new SnapshotError('invalid_type');
  }
  return {...publicKey(fields), purpose, signerScope};
}

export function scopedKeys(input: readonly ScopedKey[]): ScopedKey[] {
  if (types.isProxy(input) || !Array.isArray(input) || Object.getPrototypeOf(input) !== Array.prototype ||
      input.length > 64 || Reflect.ownKeys(input).length !== input.length + 1) {
    throw new SnapshotError('invalid_type', ['keys']);
  }
  const rows: ScopedKey[] = [];
  const seen = new Set<string>();
  for (let index = 0; index < input.length; index++) {
    const row = Object.getOwnPropertyDescriptor(input, String(index));
    if (!row?.enumerable || !Object.hasOwn(row, 'value')) throw new SnapshotError('invalid_type', ['keys']);
    try {
      const key = scopedKey(row.value);
      seen.add(JSON.stringify([key.purpose, key.signerScope, key.keyId, Buffer.from(key.key).toString('base64url')]));
      rows.push(key);
    } catch (error) {
      if (error instanceof SnapshotError) throw new SnapshotError('invalid_type', ['keys']);
      throw error;
    }
  }
  if (seen.size !== rows.length) throw new SnapshotError('duplicate_member', ['keys']);
  return rows;
}

function parsedSignature(attributes: sig.Attributes): ParsedSignature {
  return Object.freeze({...attributes, contentDigest: toTagged(attributes.contentDigest)});
}

/**
 * Parses signature attributes.
 * @since 1.7.0
 */
export function signatureAttributes(entry: JsonValue): Result<ParsedSignature> {
  return guarded<ParsedSignature>(() => {
    const captured = snapshotJson(entry);
    if (!captured.ok) return captured;
    const result = sig.attributes(captured.v);
    return result.ok ? parsedSignature(result.v) : result;
  });
}

/**
 * Identifies the exact Ed25519 public-key encoding.
 * @since 1.7.0
 */
export function signerFingerprint(key: PublicKey | ScopedKey): Result<string> {
  return guarded<string>(() => {
    if (!isPlainRecord(key)) return {ok: false, e: 'invalid_type'};
    const scoped = Object.hasOwn(key, 'purpose') || Object.hasOwn(key, 'signerScope');
    return sig.fingerprint(scoped ? scopedKey(key) : publicKey(dataFields(key, publicKeyFields)));
  });
}

export function verifyCheckedSignatures(state: CheckedState, target: SignatureTarget, keys: readonly ScopedKey[]): readonly [VerifiedSignature, ...VerifiedSignature[]] | Failure {
  const {purpose, signerScope} = dataFields(target, ['purpose', 'signerScope']);
  if (purpose !== state.kind || !keyIdentifier(signerScope)) {
    return {ok: false, e: 'invalid_type', subject: ['signer_scope']};
  }
  const pinned = scopedKeys(keys).filter(key => key.purpose === purpose && key.signerScope === signerScope);
  if (purpose === 'blueprint' && memberString(member(state.value, 'producer')!, 'identity') !== signerScope) {
    return {ok: false, e: 'signature_not_verified', subject: ['producer', 'identity']};
  }
  const entries = member(state.value, 'signatures');
  if (entries?.t !== 'arr' || entries.v.length === 0) {
    return {ok: false, e: 'signature_not_verified', subject: ['signatures']};
  }

  const facts: VerifiedSignature[] = [];
  for (const [index, entry] of entries.v.entries()) {
    const verified = sig.verifyForArtifact(entry, state.kind, state.contentDigest, pinned);
    if (!verified.ok) return {...verified, subject: ['signatures', index, ...(verified.subject ?? [])]};
    facts.push(Object.freeze({
      attributes: parsedSignature(verified.v.attributes), snapshotDigest: state.snapshotDigest,
      signerScope, keyFingerprint: verified.v.fingerprint,
    }));
  }
  return Object.freeze(facts) as readonly [VerifiedSignature, ...VerifiedSignature[]];
}

/**
 * Verifies all carried signatures against an exact checked artifact.
 * @since 1.7.0
 */
export function verifyArtifactSignatures(
  artifact: CheckedBlueprint | CheckedDeployment, target: SignatureTarget, keys: readonly ScopedKey[],
): Result<readonly [VerifiedSignature, ...VerifiedSignature[]]> {
  return guarded(() => {
    const state = checkedArtifact(artifact);
    return state ? verifyCheckedSignatures(state, target, keys) : {ok: false, e: 'invalid_type'};
  });
}
