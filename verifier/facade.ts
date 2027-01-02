// SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { PROCEDURE_NAMESPACE } from './procedure_contract.ts';
import type { ErrorCode } from './errors.ts';
import { packageChecksum, type PackageDistribution } from './package_contents.ts';
export type { PackageDistribution } from './package_contents.ts';
import * as procedure from './procedure.ts';
import * as bp from './blueprint.ts';
import * as dep from './deployment.ts';
import * as fed from './federation.ts';
import type { TerminalState } from './federation_states.ts';
import * as neg from './negotiation.ts';
import * as alg from './bounds_algebra.ts';
import * as sig from './signature.ts';
import * as compat from './compatibility.ts';
import * as imports from './reconcile.ts';
import * as corpus from './corpus.ts';
import * as runner from './runner.ts';
import * as report from './report.ts';
import { resultsDocument,canonical } from './results.ts';
import { tagged,plain,jsonValue,snapshotJson,SnapshotError } from './plain.ts';
import * as schema from './schema.ts';
import * as predicate from './predicate.ts';
import { rows } from './mapping.ts';
import { fromTagged,toTagged } from './digest.ts';

/** Known output identifiers; future values remain valid strings throughout 1.x. */
export const KNOWN_NOTICES=Object.freeze({clamp_applied:'clamp_applied',extension_deprecated:'extension_deprecated',extension_retired:'extension_retired',extension_unknown_optional_retained:'extension_unknown_optional_retained'} as const);
export type KnownNotice=typeof KNOWN_NOTICES[keyof typeof KNOWN_NOTICES];
export type Notice=KnownNotice|(string & {});
/** Known evidence surfaces, never an exhaustive proof checklist. */
export const KNOWN_EVIDENCE_SURFACES=Object.freeze({canonical:'canonical',digest:'digest',negotiation:'negotiation',structure:'structure',portability:'portability',signatures:'signatures',extensions:'extensions',bind:'bind',bounds:'bounds',compatibility:'compatibility',tenancy:'tenancy',live_policy:'live_policy',authority:'authority',effect_ownership:'effect_ownership',execution:'execution',billing:'billing',evaluation_truth:'evaluation_truth',signature_created_at:'signature_created_at',lifecycle_state:'lifecycle_state',signature_time_validity:'signature_time_validity',binding_descriptors:'binding_descriptors',binding_staleness:'binding_staleness',procedure:'procedure',identity_validity:'identity_validity',observer_trust:'observer_trust',measurement_freshness:'measurement_freshness',evidence_authenticity:'evidence_authenticity',holder_assertion_truth:'holder_assertion_truth',configuration_execution:'configuration_execution',service_implementation:'service_implementation'} as const);
export type KnownEvidenceSurface=typeof KNOWN_EVIDENCE_SURFACES[keyof typeof KNOWN_EVIDENCE_SURFACES];
export type EvidenceSurface=KnownEvidenceSurface|(string & {});
/**
 * Known binding check kinds; unknown kinds establish no familiar check.
 * @deprecated The next major version replaces generic binding labels with typed per-operation facts and scoped skips.
 */
export const KNOWN_EVIDENCE_CHECK_KINDS=Object.freeze({release_binding:'release_binding',binding_completeness:'binding_completeness',effect_recovery:'effect_recovery',binding_descriptors:'binding_descriptors',binding_staleness:'binding_staleness'} as const);
/**
 * @deprecated The next major version replaces these labels with typed per-operation binding facts and scoped skips.
 */
export type KnownEvidenceCheckKind=typeof KNOWN_EVIDENCE_CHECK_KINDS[keyof typeof KNOWN_EVIDENCE_CHECK_KINDS];
/**
 * @deprecated The next major version replaces these labels with typed per-operation binding facts and scoped skips.
 */
export type EvidenceCheckKind=KnownEvidenceCheckKind|(string & {});
/** Known returned signature identifiers; verification inputs retain their strict types. */
export const KNOWN_SIGNATURE_ALGORITHMS=Object.freeze({ed25519:'Ed25519'} as const);
export type KnownSignatureAlgorithm=typeof KNOWN_SIGNATURE_ALGORITHMS[keyof typeof KNOWN_SIGNATURE_ALGORITHMS];
export type SignatureAlgorithm=KnownSignatureAlgorithm|(string & {});
export const KNOWN_SIGNATURE_PURPOSES=Object.freeze({blueprint:'blueprint',deployment:'deployment',federation_envelope:'federation-envelope'} as const);
export type KnownSignaturePurpose=typeof KNOWN_SIGNATURE_PURPOSES[keyof typeof KNOWN_SIGNATURE_PURPOSES];
export type SignaturePurpose=KnownSignaturePurpose|(string & {});
/** A JSON value without runtime-specific types. */
export type JsonValue=null|boolean|number|string|readonly JsonValue[]|{readonly [key:string]:JsonValue};
/** A closed denial and its value-free member path. */
export interface ProtocolError {readonly code:ErrorCode;readonly subject:readonly (string|number)[]}
/** Every public operation returns a success value or a typed denial. */
export type Result<T>={readonly ok:true;readonly value:T}|{readonly ok:false;readonly error:ProtocolError};
/** Tighten-only decoder ceilings; omission uses the protocol maximum. */
export interface Bounds {readonly bytes?:number;readonly depth?:number;readonly members?:number;readonly items?:number;readonly nodes?:number;readonly string?:number;readonly key?:number;readonly number_lexeme?:number}
/** Names of the eight tighten-only decoder ceilings. */
export type CeilingKey=keyof Bounds;
/** Decode options. */
export interface DecodeOptions {readonly bounds?:Bounds}
/**
 * A read-only artifact view. Use checked snapshots when importing received Blueprints and Deployments.
 * @deprecated For Blueprints and Deployments, the next major version replaces this shared type and its `value`
 * and `canonicalBytes` access with checked handles and defensive snapshot reads.
 */
export interface Artifact {readonly kind:'blueprint'|'deployment'|'federation';readonly value:{readonly [key:string]:JsonValue};readonly canonicalBytes:Uint8Array;readonly contentDigest:string|null}
/**
 * A decoded Blueprint Core.
 * @deprecated The next major version replaces this shape with `BlueprintDraft` for authoring and `CheckedBlueprint` for verification.
 */
export type Blueprint=Artifact & {readonly kind:'blueprint';readonly contentDigest:string};
/**
 * A decoded Deployment Manifest.
 * @deprecated The next major version replaces this shape with `DeploymentDraft` for authoring and `CheckedDeployment` for verification.
 */
export type Deployment=Artifact & {readonly kind:'deployment';readonly contentDigest:string};
/** A decoded federation TaskEnvelope. */
export type FederationEnvelope=Artifact & {readonly kind:'federation'};
/** Raw Ed25519 public key supplied by the caller. */
export interface PublicKey {readonly keyId:string;readonly algorithm:'ed25519';readonly key:Uint8Array}
/** Terminal states shared by both transport codecs. */
export type { TerminalState } from './federation_states.ts';
/** The three facts a receiver can supply for conflict checking. */
export interface PriorReceipt {
  readonly taskIdentity: string;
  readonly terminalState: TerminalState;
  readonly terminalCommitment: string;
}
/** Verified terminal receipt facts. A null issuer records flat-pool verification. */
export interface ReceiptFact extends PriorReceipt {
  readonly verifiedIssuer: string | null;
}
/** Receiver-supplied trust and comparison inputs for a terminal receipt. */
export interface FederationContext {
  readonly keys?: readonly PublicKey[];
  readonly issuerKeySets?: Readonly<Record<string, readonly PublicKey[]>> | null;
  readonly issuer?: string | null;
  readonly subject?: string | null;
  readonly audience?: string | null;
  readonly mappingIdentity?: string | null;
  readonly createdAfter?: string | null;
  readonly createdBefore?: string | null;
  readonly priorReceipts?: readonly PriorReceipt[];
}
/** Task fields emitted by the A2A carrier codec. */
export interface A2aCarrier {
  readonly id: string;
  readonly status: { readonly state: string };
  readonly metadata: Readonly<Record<string, JsonValue>>;
}
/** Task fields emitted by the MCP carrier codec. */
export interface McpCarrier {
  readonly taskId: string;
  readonly status: string;
  readonly _meta: Readonly<Record<string, JsonValue>>;
}

/**
 * Negotiation support with host registrations and held schema documents.
 * Compiled entries preserve their criticality and schema pins.
 * @deprecated The next major version replaces this shape with per-side support, required namespaces, and registered semantic rules.
 */
export interface Support {readonly revisions:ReadonlySet<number>;readonly coreFields:ReadonlySet<string>;readonly registry:Readonly<Record<string,{readonly owner:string;readonly criticality:'critical'|'optional';readonly state:'reserved'|'active'|'deprecated'|'retired';readonly schemaDigest:string|null;readonly a2aUri:string|null;readonly promotedAtRevision:number|null}>>;readonly schemas:Readonly<Record<string,JsonValue>>}
/** An ordinal classification and its retained regulatory markers. */
export interface Classification {readonly ordinal:'public'|'internal'|'confidential'|'restricted';readonly markers:readonly ('pci'|'phi')[]}
/** An integer count of millionths of one unit of the named ISO 4217 currency. */
export interface Cost {readonly amount:number;readonly currency:string}
/** The closed operational and protected bound vocabulary. */
export interface BoundSet {readonly max_attempts?:number;readonly max_concurrency?:number;readonly max_cost?:Cost;readonly max_depth?:number;readonly max_descendants?:number;readonly max_elapsed_ms?:number;readonly max_fan_out?:number;readonly max_tokens?:number;readonly classification_ceiling?:Classification;readonly disclosure_ceiling?:'none'|'summary'|'detail'|'full';readonly effect_impact_ceiling?:'ordinary'|'money'|'authority'|'secret';readonly authority_trait?:'none'|'local_policy'|'external_authority_required';readonly approval_trait?:'none'|'human_required'|'separated_human_required'}
/** Three bound sources and the protected narrowing posture. */
export interface Sources {readonly blueprint:BoundSet;readonly deployment:BoundSet;readonly host:BoundSet;readonly protectedClamp?:'deny'|'acknowledge'}
/**
 * Descriptor and freshness observations; null leaves a check unverified.
 * @deprecated The next major version replaces this map with typed binding inputs and
 * timestamped observations scoped to the Deployment and adapter.
 */
export interface Observations {readonly now:string|null;readonly maxAttestationAgeMs:number|null;readonly observed:Readonly<Record<string,string>>}
/**
 * Earlier host inputs for a Procedure import. The supplied inventory carries its own attempt; the boundary and phase are supplied outside it.
 * @deprecated Before the next major version, supply a typed inventory and the host's independently
 * expected attempt, boundary, and phase using ProcedureInventoryInputs.
 */
export interface ProcedureInputs {
  readonly inventory: {
    readonly builds: Observed['identities'];
    readonly instances: readonly Readonly<Record<string,JsonValue>>[];
    readonly manifest_digest: string;
    readonly attempt: string;
  };
  readonly accepted_profiles: readonly string[];
  readonly attempt: string;
  readonly execution_boundary: string;
  readonly import_point: 'before_send'|'returned';
  readonly children: readonly (Deployment|string)[];
  readonly documents: Readonly<Record<string,JsonValue>>;
}
function procedureInputs(value: ProcedureInputs): procedure.ProcedureInputs {
  if (!value || typeof value !== 'object') return value as unknown as procedure.ProcedureInputs;
  const documents = value.documents;
  if (!documents || typeof documents !== 'object' ||
      ![Object.prototype,null].includes(Object.getPrototypeOf(documents))) {
    return {...value, documents: undefined} as unknown as procedure.ProcedureInputs;
  }
  return {...value, documents: Object.fromEntries(Object.entries(documents).map(([digest,doc])=>[digest,tagged(doc)]))};
}
/**
 * Returns the registered name of the critical Procedure extension.
 * @since 1.7.0
 */
export function procedureNamespace(): string {
  return PROCEDURE_NAMESPACE;
}
/** The shipped procedure schema for negotiation support. */
export function procedureSchema():Result<JsonValue>{return guarded(()=>plain(procedure.schema()));}
/** Hash a typed host document with its 256-bit nonce using SHA-256 over JCS. */
export function procedureDocumentCommitment(document:JsonValue):Result<string>{return guarded(()=>procedure.documentCommitment(tagged(document)));}
/**
 * Run the procedure binding stage. A denial halts this per-attempt import.
 * @deprecated Use verifyCheckedProcedure with the expected inventory context before the next major version.
 */
export function verifyProcedure(value:Deployment,inputs:ProcedureInputs):Result<Evidence>{return guarded(()=>procedure.verify({value:tagged(value.value)},procedureInputs(inputs)));}
/**
 * Exact observed build identities.
 * @deprecated The next major version replaces this shape with a Deployment-bound, timestamped build observation.
 */
export interface Observed {readonly identities:readonly {readonly kind:string;readonly name:string;readonly version:string;readonly digest:string}[]}
/**
 * The inputs for the eight-stage non-authorizing import pass.
 * @deprecated The next major version replaces this shape with strict import inputs carrying
 * the policy, clock, lifecycle snapshot, and scoped observations.
 */
export interface Inputs {readonly hostBounds:BoundSet;readonly support:Support;readonly keys:readonly PublicKey[];readonly protectedClamp:'deny'|'acknowledge';readonly observations:Observations;readonly procedure?:ProcedureInputs}
/**
 * Verified signed attributes, including the digest and purpose.
 * @deprecated The next major version replaces this shape with separate `ParsedSignature` and
 * artifact-bound `VerifiedSignature` types.
 */
export interface SignedAttributes {readonly algorithm:SignatureAlgorithm;readonly contentDigest:string;readonly createdAt:string;readonly keyId:string;readonly purpose:SignaturePurpose}
/**
 * Negotiated extension facts.
 * @deprecated The next major version replaces this shape with typed facts by artifact side and namespace.
 * Derive any `optionalRetained` display list from their disposition.
 */
export interface Negotiated {readonly protocolRevision:number;readonly criticalExtensions:readonly string[];readonly quarantinedExtensions:readonly string[];readonly optionalRetained:readonly string[];readonly notices:readonly Notice[]}
/** A clamp records the requested and effective values and narrowing source. */
export interface Clamp {readonly field:keyof BoundSet;readonly class:'operational'|'protected';readonly unit:'count'|'millisecond'|'token'|'money'|'ordinal';readonly requested:JsonValue;readonly effective:JsonValue;readonly source:'deployment'|'host';readonly acknowledged:boolean}
/** Pointwise effective bounds and their clamp evidence. */
export interface Intersection {readonly effective:BoundSet;readonly clamps:readonly Clamp[]}
/**
 * One performed or explicitly unverified check.
 * @deprecated The next major version removes caller-authored checks and the `verified` and `detail` shape.
 * Read typed facts and scoped skips from a checked import.
 */
export interface Check {readonly surface:EvidenceSurface;readonly subject:readonly (string|number)[];readonly verified:boolean;readonly detail:JsonValue}
/**
 * Typed import evidence; its unverified surfaces never form an empty set.
 * Time facts, including signing-key and signature validity periods, remain host-owned.
 * @deprecated The next major version replaces this shape with typed facts and scoped skips from a
 * checked import. Derive any retained-extension display list from typed extension
 * facts in place of `optional_extensions_retained`.
 */
export interface Evidence {readonly protocol_revision:number|null;readonly blueprint_digest:string|null;readonly deployment_digest:string|null;readonly checks:readonly Check[];readonly effective_bounds:BoundSet|null;readonly clamps:readonly Clamp[];readonly optional_extensions_retained:readonly string[];readonly not_verified:readonly EvidenceSurface[]}
/** One transport mapping row, returned as inert data. */
export interface MappingRow {readonly index:number;readonly logical_field:string;readonly a2a_location:string;readonly mcp_location:string;readonly verdict:'native'|'partial'|'extension'}
/** An integrity-checked, in-memory corpus handle. */
export interface Corpus {readonly identity:string;readonly totalCases:number}
/** A per-case verdict agreement. */
export interface CaseResult {readonly caseId:string;readonly agree:boolean}
/** An aggregate conformance summary. */
export interface Report {readonly format:'agent-blueprint-protocol-conformance-report';readonly corpus_digest:string;readonly total:number;readonly agreed:number;readonly disagreed:number;readonly agreement:boolean;readonly exit_status:0|1}
/** An identity-free, per-case results document. */
export interface ResultsDocument {readonly format:'agent-blueprint-protocol-conformance-results';readonly corpus_digest:string;readonly registry_digest:string;readonly results:readonly {readonly id:string;readonly surface:string;readonly result:Readonly<Record<string,JsonValue>>}[]}

const handles=new WeakMap<Corpus,corpus.LoadedCorpus>();
function guarded<T>(f:()=>any):Result<T> {try {const r=f();return r?.ok===false?{ok:false,error:{code:r.e as ErrorCode,subject:r.subject??[]}}:{ok:true,value:(r?.ok===true&&Object.hasOwn(r,'v')?r.v:r) as T};}catch(error){return {ok:false,error:{code:error instanceof SnapshotError?error.message as ErrorCode:'invalid_type',subject:[]}};}}
function bytes(input:Uint8Array|string):Buffer|string {if(typeof input==='string')return input;if(input instanceof Uint8Array)return Buffer.from(input);throw new TypeError();}
function support(s:Support):neg.Support {return {revisions:new Set(s.revisions),coreFields:new Set(s.coreFields),registry:{...s.registry},schemas:Object.fromEntries(Object.entries(s.schemas).map(([k,v])=>[k,tagged(v)]))};}
function artifact(kind:Artifact['kind'],result:any,mod:any):any {if(!result.ok)return result;const encoded=mod.canonicalBytes(result.v);if(!encoded.ok)return encoded;return {ok:true,v:{kind,value:plain(result.v.value),canonicalBytes:Buffer.from(encoded.v),contentDigest:kind==='federation'?null:mod.contentDigest(result.v)}};}
/** Return the sorted Blueprint Core vocabulary for the revision (since 1.1.0). */
export function blueprintMembers(revision:unknown):Result<readonly string[]>{return guarded(()=>bp.members(revision));}
/** Return the sorted Deployment Manifest vocabulary for the revision (since 1.1.0). */
export function deploymentMembers(revision:unknown):Result<readonly string[]>{return guarded(()=>dep.members(revision));}
/** Return the sorted Federation TaskEnvelope vocabulary for the revision (since 1.1.0). */
export function federationMembers(revision:unknown):Result<readonly string[]>{return guarded(()=>fed.members(revision));}
/**
 * Decode canonical Blueprint bytes under optional tightened ceilings.
 * @deprecated Use decodeCheckedBlueprint for strict imports before the next major version.
 */
export function decodeBlueprint(input:Uint8Array|string,options:DecodeOptions={}):Result<Blueprint>{return guarded(()=>artifact('blueprint',bp.decode(bytes(input),options.bounds as Record<string,unknown>|undefined),bp));}
/**
 * Decode canonical Deployment bytes under optional tightened ceilings.
 * @deprecated Use decodeCheckedDeployment for strict imports before the next major version.
 */
export function decodeDeployment(input:Uint8Array|string,options:DecodeOptions={}):Result<Deployment>{return guarded(()=>artifact('deployment',dep.decode(bytes(input),options.bounds as Record<string,unknown>|undefined),dep));}
/** Decode a canonical federation TaskEnvelope. */
export function decodeFederationEnvelope(input:Uint8Array|string,options:DecodeOptions={}):Result<FederationEnvelope>{return guarded(()=>artifact('federation',fed.decode(bytes(input),options.bounds as Record<string,unknown>|undefined),fed));}
/** Encode an artifact view's value as canonical UTF-8 bytes. */
export function canonicalBytes(value:Artifact):Result<Uint8Array>{return guarded(()=>Buffer.from(canonical(value.value)));}
/**
 * Negotiate revision, required fields, and extensions.
 * @deprecated Use negotiateChecked for checked artifacts and required host semantics before the next major version.
 */
export function negotiate(value:Blueprint|Deployment,options:Support):Result<Negotiated>{return guarded(()=>neg.negotiate(tagged(value.value),support(options)));}
/** Intersect three total bound sources and record every narrowing. */
export function intersect(options:Sources):Result<Intersection>{return guarded(()=>{const r=alg.intersect(options.blueprint as any,options.deployment as any,options.host as any,options.protectedClamp??'deny');return r.ok?{ok:true,v:{effective:r.v.effective,clamps:r.v.clamps.map(c=>({field:c.field,class:c.cls,unit:c.cls==='protected'?'ordinal':c.field==='max_cost'?'money':c.field==='max_elapsed_ms'?'millisecond':c.field==='max_tokens'?'token':'count',requested:jsonValue(c.requested),effective:jsonValue(c.effective),source:c.source,acknowledged:c.acknowledged}))}}:r;});}
/** Report whether a candidate widens its baseline or the sets cannot be compared. */
export function widens(candidate: BoundSet, baseline: BoundSet): Result<boolean> {
  return guarded(() => alg.widens(candidate as Record<string, unknown>, baseline as Record<string, unknown>));
}
/** A named JSON port value supplied to a predicate. */
export interface PredicateInput {
  readonly name: string;
  readonly value: JsonValue;
}

/** Check a JSON instance against the protocol's bounded schema dialect. */
export function validateSchemaInstance(document: JsonValue, instance: JsonValue): Result<true> {
  return guarded(() => {
    const schemaValue = snapshotJson(document);
    if (!schemaValue.ok) return schemaValue;
    const instanceValue = snapshotJson(instance);
    if (!instanceValue.ok) return instanceValue;
    const result = schema.validateInstance(schemaValue.v, instanceValue.v, schema.dialect());
    return result.ok ? true : result;
  });
}

/** Evaluate one predicate against a bounded set of named JSON port values. */
export function evaluatePredicate(expression: JsonValue, inputs: readonly PredicateInput[]): Result<boolean> {
  return guarded(() => {
    const expressionValue = snapshotJson(expression);
    if (!expressionValue.ok) return expressionValue;
    const rows = snapshotJson(inputs);
    if (!rows.ok) return rows;
    if (rows.v.t !== 'arr') return {ok: false, e: 'invalid_type', subject: ['inputs']};

    const ports = new Map<string, ReturnType<typeof tagged>>();
    for (const [index, row] of rows.v.v.entries()) {
      const subject = ['inputs', index];
      if (row.t !== 'obj' || row.v.length !== 2) return {ok: false, e: 'invalid_type', subject};
      const fields = new Map(row.v);
      const name = fields.get('name');
      const value = fields.get('value');
      if (name?.t !== 'str' || !value) return {ok: false, e: 'invalid_type', subject};
      if (ports.has(name.v)) return {ok: false, e: 'duplicate_member', subject};
      ports.set(name.v, value);
    }
    return predicate.evaluate(expressionValue.v, ports);
  });
}

/**
 * Verify exact observed build identities against a Deployment.
 * @deprecated Use verifyCheckedCompatibility with a timestamped host observation before the next major version.
 */
export function verifyCompatibility(value:Deployment,observed:Observed):Result<Evidence>{return guarded(()=>{
  const result=compat.verify({value:tagged(value.value)},observed as any);
  if (!result.ok) return result;
  return {ok:true,v:{protocol_revision:value.value.protocol_revision,blueprint_digest:null,deployment_digest:null,effective_bounds:null,clamps:[],optional_extensions_retained:[],checks:result.checks,not_verified:[...imports.HOST_OWNED]}};
});}
/**
 * Run the eight-stage import pass and return non-authorizing evidence.
 * @deprecated Use strictImport to check the host import policy before the next major version.
 */
export function reconcile(blueprint:Blueprint,deployment:Deployment,options:Inputs):Result<Evidence>{return guarded(()=>{return imports.reconcile({value:tagged(blueprint.value)},{value:tagged(deployment.value)},{...options,procedure:options.procedure==null?undefined:procedureInputs(options.procedure),hostBounds:options.hostBounds as any,support:support(options.support),keys:options.keys.map(key=>({keyId:key.keyId,key:key.algorithm==='ed25519'?key.key:new Uint8Array()})),observations:options.observations as dep.Observations});});}
/** Return the 23 transport mapping rows as data. */
export function federationMapping():Result<readonly MappingRow[]>{return guarded(()=>rows.map(row=>({...row})));}
/** Return the tagged digest of the canonical transport mapping rows (since 1.5.0). */
export function federationMappingIdentity():Result<string>{return guarded(fed.mappingIdentity);}
/** Compute the tagged terminal commitment from an envelope. */
export function terminalCommitment(envelope: FederationEnvelope): Result<string> {
  return guarded(() => {
    const result = fed.terminalCommitment({ value: tagged(envelope.value) });
    return result.ok ? toTagged(result.v) : result;
  });
}

/** Verify a terminal receipt against receiver-supplied keys and comparison facts. */
export function verifyCommitment(envelope: FederationEnvelope, context: FederationContext): Result<ReceiptFact> {
  return guarded(() => {
    const convertKeys = (pool: readonly PublicKey[]): sig.PublicKey[] => pool.map(key => ({
      keyId: key.keyId, key: key.algorithm === 'ed25519' ? key.key : new Uint8Array(),
    }));
    const { keys, issuerKeySets, priorReceipts = [], ...pins } = context;
    const priors: fed.PriorReceipt[] = [];
    if (!Array.isArray(priorReceipts)) return { ok: false, e: 'invalid_type', subject: ['prior_receipts'] };
    for (const prior of priorReceipts) {
      const commitment = fromTagged(prior?.terminalCommitment);
      if (!commitment.ok) return { ok: false, e: 'invalid_type', subject: ['prior_receipts'] };
      priors.push({
        taskIdentity: prior.taskIdentity,
        terminalState: prior.terminalState,
        terminalCommitment: commitment.v,
      });
    }
    if (issuerKeySets != null &&
        (typeof issuerKeySets !== 'object' || ![Object.prototype, null].includes(Object.getPrototypeOf(issuerKeySets)) ||
          Object.getOwnPropertyNames(issuerKeySets).some(issuer => !Array.isArray(issuerKeySets[issuer])))) {
      return { ok: false, e: 'invalid_type', subject: ['issuer_key_sets'] };
    }
    if (issuerKeySets == null && keys !== undefined && !Array.isArray(keys)) {
      return { ok: false, e: 'invalid_type', subject: ['keys'] };
    }
    const result = fed.verifyCommitment({ value: tagged(envelope.value) }, {
      ...pins,
      keys: issuerKeySets == null ? convertKeys(keys ?? []) : [],
      issuerKeySets: issuerKeySets == null ? null : Object.fromEntries(
        Object.getOwnPropertyNames(issuerKeySets).map(issuer => [issuer, convertKeys(issuerKeySets[issuer]!)]),
      ),
      priorReceipts: priors,
    });
    return result.ok ? { ok: true, v: {
      ...result.v, terminalCommitment: toTagged(result.v.terminalCommitment),
    } } : result;
  });
}

/** Reconstruct and validate the envelope in an A2A task carrier. */
export function fromA2aCarrier(carrier: A2aCarrier | JsonValue): Result<FederationEnvelope> {
  return guarded(() => artifact('federation', fed.fromA2aCarrier(tagged(carrier)), fed));
}

/** Reconstruct and validate the envelope in an MCP task carrier. */
export function fromMcpCarrier(carrier: McpCarrier | JsonValue): Result<FederationEnvelope> {
  return guarded(() => artifact('federation', fed.fromMcpCarrier(tagged(carrier)), fed));
}

/** Encode an envelope as an A2A task carrier. */
export function toA2aCarrier(envelope: FederationEnvelope): Result<A2aCarrier> {
  return guarded(() => {
    const result = fed.toA2aCarrier({ value: tagged(envelope.value) });
    return result.ok ? plain(result.v) : result;
  });
}

/** Encode an envelope as an MCP task carrier. */
export function toMcpCarrier(envelope: FederationEnvelope): Result<McpCarrier> {
  return guarded(() => {
    const result = fed.toMcpCarrier({ value: tagged(envelope.value) });
    return result.ok ? plain(result.v) : result;
  });
}

/**
 * Verify a detached signature and return the verified attributes.
 * @deprecated Use verifyArtifactSignatures for artifact-bound verification before the next major version.
 */
export function verifySignature(entry:JsonValue,keys:readonly PublicKey[]):Result<SignedAttributes>{return guarded(()=>{const r=sig.verify(tagged(entry),keys.map(key=>({keyId:key.keyId,key:key.algorithm==='ed25519'?key.key:new Uint8Array()})));return r.ok?{ok:true,v:{...r.v,contentDigest:toTagged(r.v.contentDigest)}}:r;});}
/** Load and integrity-check a corpus from a path-to-bytes map. */
export function loadCorpus(files:ReadonlyMap<string,Uint8Array>,options:{readonly priorCensus?:boolean}={}):Result<Corpus>{return guarded(()=>{const r=(options.priorCensus?corpus.loadPriorCensus:corpus.load)(new Map([...files].map(([k,v])=>{if(!(v instanceof Uint8Array))throw new TypeError();return [k,Buffer.from(v)];})));if(!r.ok)return r;const handle={identity:r.v.identity,totalCases:r.v.caseIds.size};handles.set(handle,r.v);return {ok:true,v:handle};});}
/** Execute every loaded corpus case. */
export function runCorpus(value:Corpus):Result<readonly (readonly CaseResult[])[]>{return guarded(()=>runner.run(handles.get(value)));}
/** Build the unchanged aggregate report from a corpus run. */
export function buildReport(value: Corpus, results: readonly (readonly CaseResult[])[]): Result<Report> {
  return guarded(() => {
    const loaded = handles.get(value);
    if (!loaded) return { ok: false, e: 'invalid_type' };
    const encoded = report.toBytes(loaded, results);
    return typeof encoded === 'string' ? JSON.parse(encoded) : encoded;
  });
}
/** Build canonical, identity-free per-case results from the implementation. */
export function buildResultsDocument(value:Corpus):Result<ResultsDocument>{return guarded(()=>resultsDocument(handles.get(value)!));}


/** Check the installed root against the distribution's checksum in a trusted release manifest. */
export function verifyPackageContents(
  root: string, distribution: PackageDistribution, expected: unknown,
): Result<true> {
  const subject = ['package_checksums', distribution];
  if (typeof expected !== 'string' || !/^sha-256:[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048](?![\s\S])/.test(expected)) {
    return {ok: false, error: {code: 'digest_encoding_invalid', subject}};
  }

  let actual: string;
  try {
    actual = packageChecksum(root, distribution);
  } catch {
    return {ok: false, error: {code: 'invalid_constraint', subject}};
  }
  return actual === expected
    ? {ok: true, value: true}
    : {ok: false, error: {code: 'digest_mismatch', subject}};
}
