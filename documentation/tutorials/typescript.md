# TypeScript guide

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for TypeScript developers integrating the verifier. You will install the ESM package, decode an [artifact](../topics/protocol/glossary.md), inspect typed errors, strictly import a signed pair, check a call, and run the CLI.

## Prerequisites

Use a supported [Node.js version](../topics/releases/stability.md). The package is ESM-only and has no runtime dependencies. It exports the package root and `package.json`. Importing the library does not run the CLI or access the filesystem. Public byte inputs use `Uint8Array`, and the public types work without Node global declarations.

## Install and decode

In a new working directory, run `npm init -y` and use the [pinned install command](../../README.md). The package ships the canonical samples under `dist/examples/`.

Save the following block as `verify.mjs`, then run `node verify.mjs`. It prints `valid`.

```js
import { readFileSync } from "node:fs";
import { decodeCheckedBlueprint } from "@agent-blueprint-protocol/verifier";

const result = decodeCheckedBlueprint(readFileSync(new URL("./dist/examples/echo-blueprint.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
console.log(result.ok ? "valid" : result.error.code); // valid
```

Decoding checks canonical bytes, structure, portability, and the content digest. The sample is unsigned; decoding establishes no cryptographic signature.

### Run the TypeScript examples

Node 24 can run the erasable TypeScript in the `.mts` files below directly. To also check their types, install the development tools once:

```sh
npm install --save-dev typescript @types/node
```

For each named file, run `npx tsc --strict --module nodenext --moduleResolution nodenext --target es2022 --types node --skipLibCheck false --noEmit <filename.mts>`, then `node <filename.mts>`. Each file is independent unless a prerequisite is stated.

### Read a denial

Save this block as `denial.mts` and run `node denial.mts`. Check
`ok` before reading the value or the typed denial.

```ts
import { decodeCheckedBlueprint } from "@agent-blueprint-protocol/verifier";

const result = decodeCheckedBlueprint('{"unknown":true}');
if (result.ok) throw new Error("Expected a denial");
console.log(result.error.code); // unknown_member
```

For exhaustive handling of the closed `ErrorCode` union, see
[Handle typed errors](../how-to/handling-errors.md).

## Strictly import a pair and check one call

Save this block as `strict-import.mts`. It creates revision 2 artifacts from
the installed examples, signs them with two throwaway keys, and then runs the
host checks. The producer and host share the exercise's release record. In a
real import, retrieve the publisher and deployer pins through trusted
configuration and observe the installed inventory and adapter independently.
Authorization stays separate.

```ts
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { readFileSync } from "node:fs";
import {
  blueprintMembers, blueprintSnapshot, canonicalDraftBytes, checkCall,
  checkModelCall, checkRunLimits, decodeCheckedBlueprint, decodeCheckedDeployment,
  deploymentMembers, deploymentSnapshot, draftBlueprint, draftDeployment,
  importEvidence, importScope, signerFingerprint, strictImport,
  type BindingObservation, type Call, type ImportInputs, type ImportPolicy,
  type ImportSkip, type JsonValue, type LifecycleSnapshot, type Result,
  type ScopedKey, type SignerRequirement, type StrictSupport,
} from "@agent-blueprint-protocol/verifier";

function value<T>(result: Result<T>): T {
  if (!result.ok) throw new Error(JSON.stringify(result.error));
  return result.value;
}

function deny<T>(result: Result<T>, code: string, subject?: (string | number)[]) {
  if (result.ok) throw new Error("Expected " + code);
  assert.equal(result.error.code, code);
  if (subject) assert.deepEqual(result.error.subject, subject);
}

const packagePath = import.meta.resolve("@agent-blueprint-protocol/verifier/package.json");
const example = (name: string) =>
  readFileSync(new URL("./dist/examples/" + name + ".json", packagePath));

const clock = Date.parse("2026-08-20T00:00:01Z");
const createdAt = "2026-08-20T00:00:00Z";

const digest = (domain: string, bytes: Uint8Array | string) =>
  "sha-256:" + createHash("sha256")
    .update("agent-blueprint-protocol/" + domain).update(Uint8Array.of(0))
    .update(bytes).digest("base64url");

const schema = { type: "object" };
// This fixed schema pair is already in canonical member order.
const schemaDigest = digest("binding-schema", JSON.stringify({
  argument_schema: schema, result_schema: schema,
}));
const interfaceDigest = digest("extension-schema", "{}");
const recoveryBuild = {
  kind: "adapter", name: "recovery-client", version: "1.0.0",
  digest: digest("extension-schema", "fixture adapter build"),
};

function signArtifact(source: Record<string, JsonValue>, purpose: "blueprint" | "deployment", keyId: string) {
  const { privateKey, publicKey } = generateKeyPairSync("ed25519");
  const field = purpose === "blueprint" ? "content_digest" : "deployment_digest";
  const draft = (body: JsonValue) => purpose === "blueprint"
    ? value(draftBlueprint(body))
    : value(draftDeployment(body));
  const body = { ...source };
  delete body[field];
  // This fixture contains only ASCII member names and integer numbers.
  const coveredBytes = JSON.stringify(body, (_name, item: unknown) => {
    if (item === null || typeof item !== "object" || Array.isArray(item)) return item;
    const entries = Object.entries(item as Record<string, JsonValue>);
    entries.sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
    return Object.fromEntries(entries);
  });
  const contentDigest = digest(purpose + "-content", coveredBytes);

  // These fixed header and attribute objects are in canonical member order.
  const header = { alg: "Ed25519", b64: false, crit: ["b64"], kid: keyId };
  const attrs = {
    algorithm: "Ed25519", content_digest: contentDigest,
    created_at: createdAt, key_id: keyId, purpose,
  };
  const encodedHeader = Buffer.from(JSON.stringify(header)).toString("base64url");
  const signature = sign(null, Buffer.from(encodedHeader + "." + JSON.stringify(attrs)), privateKey);
  const bytes = value(canonicalDraftBytes(draft({
    ...body, [field]: contentDigest,
    signatures: [{ protected: header, signed_attributes: attrs, signature: signature.toString("base64url") }],
  })));
  return { bytes, contentDigest, publicKey: publicKey.export({ format: "der", type: "spki" }).subarray(-32) };
}

const bpExample = value(blueprintSnapshot(value(decodeCheckedBlueprint(example("echo-blueprint"))))).value;
const depExample = value(deploymentSnapshot(value(decodeCheckedDeployment(example("echo-deployment"))))).value;
const bp = signArtifact({ ...bpExample, protocol_revision: 2 }, "blueprint", "publisher-key");
const deploymentSource = {
  ...depExample, protocol_revision: 2,
  blueprint_release: {
    blueprint_id: "example.demo/echo", release_number: 1, content_digest: bp.contentDigest,
  },
  build_identities: [recoveryBuild, ...(depExample.build_identities as readonly JsonValue[])],
  tool_bindings: (depExample.tool_bindings as readonly Record<string, JsonValue>[]).map(binding => ({
    ...binding, schema_digest: schemaDigest,
  })),
};
const dep = signArtifact(deploymentSource, "deployment", "deployment-key");

// Host trust policy. Scope is independent of the key ID supplied in a signature.
function pinned(purpose: ScopedKey["purpose"], signerScope: string, keyId: string, key: Uint8Array): SignerRequirement {
  const publicKey = { keyId, key, algorithm: "ed25519" } as const;
  return {
    signerScope, keys: [{ ...publicKey, purpose, signerScope }],
    required: [value(signerFingerprint(publicKey))], additional: [],
  };
}

const publisher = pinned("blueprint", "example.demo", "publisher-key", bp.publicKey);
const deployer = pinned("deployment", "example.deployment", "deployment-key", dep.publicKey);
const classification = { ordinal: "internal", markers: [] } as const;
const read = "example.demo.read_shape";
const mutation = "record_summary";
const adapter = "example.adapters.tools";
const mutationAdapter = "example.adapters.effects.tools";
const support: StrictSupport = {
  revisions: [2], coreFields: value(blueprintMembers(2)),
  requiredCoreFields: [], requiredExtensions: [], extensions: {}, eligibility: {},
};
const rule = (kind: string) => ({
  kind, schema, predicate: { op: "eq", path: ["body", "kind"], value: kind },
});
const policy: ImportPolicy = {
  name: "example-host", blueprintSigners: publisher, deploymentSigners: deployer,
  release: {
    kind: "exact", publisher: "example.demo", blueprintId: "example.demo/echo",
    releaseNumber: 1, contentDigest: bp.contentDigest,
  },
  blueprintSupport: support,
  deploymentSupport: {
    ...support, coreFields: value(deploymentMembers(2)),
    eligibility: {
      beneficiary: [rule("beneficiary_band")], owner: [rule("owner_band")],
      runtimePrincipal: [rule("runtime_band")],
    },
  },
  requiredOperations: [read, mutation], skippable: [],
  hostBounds: {
    max_attempts: 3, max_concurrency: 2, max_cost: { amount: 1000, currency: "USD" },
    max_depth: 8, max_descendants: 64, max_elapsed_ms: 60000, max_fan_out: 4, max_tokens: 100000,
    classification_ceiling: classification, disclosure_ceiling: "summary",
    effect_impact_ceiling: "ordinary", authority_trait: "none", approval_trait: "none",
  },
  protectedClamp: "acknowledge", maximumImpact: "ordinary",
  timeLimits: { lifecycle: 1000, signature: 10000, attestation: 10000, observation: 1000 },
  recoveryProfiles: { [mutation]: interfaceDigest },
};

const active = [["blueprint", publisher, bp.contentDigest], ["deployment", deployer, dep.contentDigest]] as const;
function readLifecycle(now: number): LifecycleSnapshot {
  return {
    observedAt: now, validUntil: now + 1000,
    artifacts: active.map(([side, pin, digest]) => ({
      side, signerScope: pin.signerScope, digest, state: "active",
    })),
    keys: active.map(([purpose, pin]) => ({
      purpose, signerScope: pin.signerScope, fingerprint: pin.required[0],
      state: "active", notBefore: clock - 2000, notAfter: clock + 10000,
    })),
  };
}

// Exercise readings from the host's inventory and installed adapters.
const deploymentDigest = dep.contentDigest;
const descriptorDigest = "sha-256:VpMcbixeDnkz4W6WwFyJVm3BG_n8s1jEZANpZLvZEKI";
const observation = (operation: string, adapter: string): BindingObservation => ({
  deploymentDigest, operation, adapter, observedAt: clock,
  descriptorDigest, argumentSchema: schema, resultSchema: schema,
});
const readObservation = observation(read, adapter);
const mutationObservation = observation(mutation, mutationAdapter);
const inputs: ImportInputs = {
  policy, clock, lifecycle: readLifecycle(clock),
  bindingObservations: [readObservation, mutationObservation],
  installedBuilds: {
    deploymentDigest, observedAt: clock,
    builds: [recoveryBuild, {
      kind: "package", name: "agent_blueprint_protocol", version: "0.1.0",
      digest: "sha-256:5JPgXuHZCEXmNHvHfvBfM6jAp9JiMTvqf6y3n4YchnY",
    }],
  },
  recovery: [{
    deploymentDigest, operation: mutation, adapter: mutationAdapter,
    effectOwnerAdapter: "example.adapters.effects", observedAt: clock,
    build: recoveryBuild, interfaceDigest, statusLookup: "observed",
  }],
  procedure: null, acknowledgments: [],
};

const blueprint = value(decodeCheckedBlueprint(bp.bytes));
const deployment = value(decodeCheckedDeployment(dep.bytes));
const checked = value(strictImport(blueprint, deployment, inputs));
const scope = value(importScope(checked)); // Keep in host-owned state.
const evidence = value(importEvidence(checked, scope));
assert.equal(evidence.binding.operations.find(row => row.operation === read)?.schemaLinkage, "verified");

deny(strictImport(blueprint, deployment, { ...inputs, bindingObservations: [mutationObservation] }),
  "binding_incomplete", ["observations", read, "descriptor_observation"]);

const otherKey = generateKeyPairSync("ed25519").publicKey.export({ format: "der", type: "spki" }).subarray(-32);
const wrongSigner = pinned("deployment", "example.deployment", "deployment-key", otherKey);
deny(strictImport(blueprint, deployment, { ...inputs, policy: { ...policy, deploymentSigners: wrongSigner } }),
  "signature_not_verified", ["deployment", "signatures", 0]);

const stale = { ...readObservation, observedAt: clock - policy.timeLimits.observation - 1 };
deny(strictImport(blueprint, deployment, { ...inputs, bindingObservations: [stale, mutationObservation] }),
  "binding_attestation_stale", ["observations", read, "observed_at"]);

const ack: ImportSkip = { check: ["installed_builds", "deployment"], reason: "missing_observation" };
const omitted = { ...inputs, installedBuilds: null, policy: { ...policy, skippable: [ack.check] } };
deny(strictImport(blueprint, deployment, omitted), "invalid_constraint", ["acknowledgments"]);
const withSkip = value(strictImport(blueprint, deployment, { ...omitted, acknowledgments: [ack] }));
const skipScope = value(importScope(withSkip));
assert.deepEqual(value(importEvidence(withSkip, skipScope)).acknowledgments, [ack]);

const request: Call = {
  phase: "before_send", id: "example.call", blueprintDigest: bp.contentDigest, deploymentDigest,
  operation: read, kind: "read", adapter, descriptorDigest, schemaDigest, impact: "ordinary",
  maximumImpact: "ordinary", classification, classificationCeiling: classification,
  disclosureCeiling: "summary", argumentBytes: Buffer.from('{"shape":"square"}'),
  attempt: null, executionBoundary: null, effectOwnerAdapter: null, recoveryInterfaceDigest: null,
  resultBytes: null, resultClassification: null, expectedCommitment: null,
};
const sent = value(checkCall(checked, { scope, clock, lifecycle: readLifecycle(clock) }, request));
const savedCommitment = sent.commitment;
// Apply sent.bounds and make the host decision before sending the read.
const { shape } = JSON.parse(Buffer.from(request.argumentBytes).toString("utf8")) as { shape: string };
const sides = new Map([["square", 4], ["triangle", 3]]).get(shape);
if (sides === undefined) throw new Error("Unknown shape");
const response = Buffer.from(JSON.stringify({ shape, sides }));

const returned: Call = {
  ...request, phase: "returned", resultBytes: response,
  resultClassification: classification, expectedCommitment: savedCommitment,
};
const returnedAt = clock + 1;
const context = { scope, clock: returnedAt, lifecycle: readLifecycle(returnedAt) };
assert.ok(value(checkCall(checked, context, returned)).resultDigest);
deny(checkCall(checked, context, { ...returned, argumentBytes: Buffer.from('{"shape":"circle"}') }),
  "digest_mismatch", ["call", "expected_commitment"]);

const observed = { attempts: 2, concurrency: 1, children: 0, descendants: 0, depth: 0, elapsedMs: 1 };
const step = { kind: "attempt", elapsedMs: 2 } as const;
assert.equal(value(checkRunLimits(checked, context, observed, step)).projected.attempts, 3);
deny(checkRunLimits(checked, context, { ...observed, attempts: 3 }, step),
  "invalid_constraint", ["run", "attempts"]);

const model = { modelRole: "reasoner", maxTokens: 50000, maxCost: { amount: 500, currency: "USD" } };
assert.equal(value(checkModelCall(checked, context, model)).declared.modelRole, "reasoner");
console.log("import and call checked");
```

The host's signed-release pin and both signer requirements apply before it
uses any evidence. The import compares signed attestation time separately
from the host's observation time. The host and producer agree on the
descriptor bytes. The host measures the installed descriptor and supplies its
schemas, build identities and recovery observation.

Both call phases compare identities, freshness and lifecycle. The first
validates arguments and reports applicable bounds and obligations. The second
also compares the saved commitment and validates the result. Revision 1
leaves adapter schema linkage undefined.

The host supplies and stores current usage. The run check projects one step.
The revision 2 model role, token and cost limits apply to one call. For
specific omissions and the single source of host input requirements, see
[host integration](../how-to/host-integration.md).

## Verify procedure identity

Save this block as `procedure.mts`. It uses the shipped case's separate
artifact and host-input fixtures. A real host collects its own attempt
inputs. See [procedure identity](../topics/protocol/procedure-identity.md)
for how to supply the same check during strict import.

```ts
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  decodeCheckedDeployment, procedureInventoryCommitment, procedureNamespace,
  procedureSchema, verifyCheckedProcedure, type ProcedureInventoryInputs,
} from "@agent-blueprint-protocol/verifier";

const path = new URL("./dist/corpus/cases/procedure-verify.json",
  import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"));
type FixtureInputs = {
  inventory: Pick<ProcedureInventoryInputs["inventory"], "builds" | "instances" | "attempt"> &
    { manifest_digest: string };
  accepted_profiles: readonly string[];
  attempt: string;
  execution_boundary: string;
  documents: ProcedureInventoryInputs["documents"];
};
const { cases } = JSON.parse(readFileSync(path, "utf8")) as {
  cases: { id: string; input: { text: string; inputs: FixtureInputs } }[];
};
const schema = procedureSchema();
if (!schema.ok) throw new Error(schema.error.code);
const heldSchemas = { [procedureNamespace()]: schema.value };
assert.equal(Object.keys(heldSchemas).length, 1);

function readCase(name: string, phase: ProcedureInventoryInputs["phase"]) {
  const fixture = cases.find(({ id }) => id === name);
  if (!fixture) throw new Error("Missing procedure fixture");
  const { text, inputs: source } = fixture.input;
  const deployment = decodeCheckedDeployment(text);
  if (!deployment.ok) throw new Error(deployment.error.code);

  const inputs: ProcedureInventoryInputs = {
    inventory: {
      manifestDigest: source.inventory.manifest_digest,
      attempt: source.inventory.attempt,
      executionBoundary: source.execution_boundary, phase,
      builds: source.inventory.builds, instances: source.inventory.instances,
    },
    attempt: source.attempt, executionBoundary: source.execution_boundary, phase,
    acceptedProfiles: source.accepted_profiles, children: [], documents: source.documents,
  };
  return { deployment: deployment.value, inputs };
}

const { deployment, inputs } = readCase("procedure-configuration", "before_send");
const result = verifyCheckedProcedure(deployment, inputs);
if (!result.ok) throw new Error(result.error.code);
const commitment = procedureInventoryCommitment(inputs.inventory);
if (!commitment.ok) throw new Error(commitment.error.code);
assert.equal(result.value.phase, "before_send");
assert.equal(result.value.commitment, commitment.value);

const differentPhase = verifyCheckedProcedure(deployment, { ...inputs, phase: "returned" });
assert.deepEqual(differentPhase, {
  ok: false, error: { code: "binding_incomplete", subject: ["inventory", "phase"] },
});

const missing = verifyCheckedProcedure(deployment, { ...inputs, documents: {} });
if (missing.ok || missing.error.code !== "binding_incomplete") {
  throw new Error("Expected a missing-document denial");
}

const returned = readCase("procedure-returned", "returned");
const received = verifyCheckedProcedure(returned.deployment, returned.inputs);
if (!received.ok) throw new Error(received.error.code);
assert.equal(received.value.phase, "returned");
```

## Member vocabularies

`blueprintMembers(1)`, `deploymentMembers(1)`, and `federationMembers(1)` return
sorted names from the same tables as their decoders: 18 Blueprint Core members,
19 Deployment Manifest members, and 23 Federation TaskEnvelope members.
Blueprint and Deployment also accept revision 2. Federation accepts revision 1.
Unsupported integer revisions return `protocol_revision_unsupported` with
subject `["protocol_revision"]`; non-integers return `invalid_type`.

Declare only the core fields the host supports, separately on each artifact
side. The federation vocabulary is separate.

```ts
import { blueprintMembers, deploymentMembers, federationMembers } from "@agent-blueprint-protocol/verifier";
const blueprint = blueprintMembers(2);
const deployment = deploymentMembers(2);
const federation = federationMembers(1);
if (!blueprint.ok || !deployment.ok || !federation.ok) throw new Error("Unsupported revision");
console.log(blueprint.value.length, deployment.value.length, federation.value.length); // 18 19 23
```

## CLI

Run the installed verifier against its embedded corpus:

```sh
npx @agent-blueprint-protocol/verifier@1.7.0-rc.1
```

The command prints an aggregate report. If it exits `2` because the embedded
corpus is unreadable or invalid, restore the package from the registry.
The [CI guide](../how-to/verifying-in-ci.md) describes the exit codes, options,
and the key file for verifying terminal receipts.

## Package-root reference

All fallible functions below return `Result<T>`. `procedureNamespace()` returns a string directly. On denial, read `error.code` and the value-free `error.subject` path; never read `value` before checking `ok`. Parameters are required unless a default is shown. Read-only types describe data, not permission. The source contracts are [facade.ts](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/verifier/facade.ts) and [index.ts](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/verifier/index.ts).

| Export and signature (outer return is `Result<…>`) | Inputs, defaults, and success value |
|---|---|
| `draftBlueprint(value: JsonValue, bounds: Bounds = {})`, `draftDeployment(value: JsonValue, bounds: Bounds = {})` | Bounded authored `BlueprintDraft` or `DeploymentDraft`. Finish the declared digest and signatures before publishing. |
| `canonicalDraftBytes(draft: BlueprintDraft \| DeploymentDraft, bounds: Bounds = {})` → `Uint8Array` | Canonical encoding under the output limits. |
| `decodeCheckedBlueprint(input: Uint8Array \| string, options: DecodeOptions = {})`, `decodeCheckedDeployment(input: Uint8Array \| string, options: DecodeOptions = {})` | `CheckedBlueprint` or `CheckedDeployment` with a received-byte source. |
| `checkBlueprint(draft: BlueprintDraft, limits: Bounds = {})`, `checkDeployment(draft: DeploymentDraft, limits: Bounds = {})` | Checked local encoding with an encoded-draft source. |
| `blueprintSnapshot(artifact: CheckedBlueprint)`, `deploymentSnapshot(artifact: CheckedDeployment)` | `ArtifactSnapshot` with revision, content digest, snapshot digest, source, parser bounds, frozen value and a fresh byte array. |
| `signatureAttributes(entry: JsonValue)` → `ParsedSignature` | Parsed attributes. |
| `signerFingerprint(key: PublicKey \| ScopedKey)` → `string` | Tagged fingerprint of raw Ed25519 public bytes. |
| `verifyArtifactSignatures(artifact: CheckedBlueprint \| CheckedDeployment, target: SignatureTarget, keys: readonly ScopedKey[])` → `readonly VerifiedSignature[]` | Every carried signature checked for purpose, digest and independent signer scope. |
| `strictImport(blueprint: CheckedBlueprint, deployment: CheckedDeployment, input: ImportInputs)` → `CheckedImport` | Host policy and all required import inputs. |
| `importScope(checked: CheckedImport)` → `ImportScope` | Scope of an import the host just performed. |
| `importEvidence(checked: CheckedImport, scope: ImportScope)` → `ImportEvidence` | Checked facts and scoped omissions, read with the independently held scope. |
| `checkCall(checked: CheckedImport, context: CallContext, call: Call)` → `CallFacts` | Before-send or returned call. Returns compared identities, effective obligations and commitment. |
| `checkRunLimits(checked: CheckedImport, context: CallContext, observed: RunUse, step: RunStep)` → `RunFacts` | Compare a proposed step to the six structural limits. |
| `checkModelCall(checked: CheckedImport, context: CallContext, input: ModelCall)` → `ModelCallFacts` | Revision 2 role, token and cost check for one call. |
| `negotiateChecked(artifact: CheckedBlueprint \| CheckedDeployment, posture: StrictSupport, inputs: ProcedureInventoryInputs \| null = null)` → `StrictOutcome` | Check host-required core and extension semantics. Procedure inputs apply to a critical Procedure on a Deployment. |
| `verifyCheckedBinding(deployment: CheckedDeployment, blueprint: CheckedBlueprint, inputs: BindingInputs)` → `BindingFacts` | Compare linked release and the supplied operations, observations and recovery. |
| `verifyCheckedCompatibility(deployment: CheckedDeployment, inputs: CompatibilityInputs)` → `CompatibilityFacts` | Compare the Deployment-bound installed build inventory at the supplied clock. |
| `procedureNamespace()` → `string` | Registration key for Procedure support. |
| `procedureSchema()` → `JsonValue` | Held schema for the compiled Procedure namespace. |
| `procedureDocumentCommitment(document: JsonValue)` → `string` | Tagged document digest keyed in the host inventory. |
| `procedureInventoryCommitment(inventory: ProcedureInventory)` → `string` | Tagged commitment of the inventory including attempt, boundary and phase. |
| `verifyCheckedProcedure(deployment: CheckedDeployment, inputs: ProcedureInventoryInputs)` → `ProcedureInventoryFacts` | Inventory checks against independent host expectations. |
| `validateSchemaInstance(document: JsonValue, instance: JsonValue)` → `true` | Validate an instance against a schema in the protocol dialect. |
| `evaluatePredicate(expression: JsonValue, inputs: readonly PredicateInput[])` → `boolean` | Evaluate a predicate over named values; a valid false result is `ok: true`. |
| `decodeFederationEnvelope(input: Uint8Array \| string, options: DecodeOptions = {})` → `FederationEnvelope` | Check canonical envelope structure and portability. |
| `blueprintMembers(revision: unknown)`, `deploymentMembers(revision: unknown)`, `federationMembers(revision: unknown)` → `readonly string[]` | Sorted names for a supported revision. |
| `canonicalBytes(value: Artifact)` → `Uint8Array` | Encode an envelope view's JSON value. For checked Blueprints and Deployments, read snapshot bytes. |
| `intersect(options: Sources)` → `Intersection` | Intersect three total bound sets. Protected clamps default to `"deny"`. |
| `widens(candidate: BoundSet, baseline: BoundSet)` → `boolean` | Report widening. Malformed, incomplete or incomparable inputs yield `true`. |
| `federationMapping()` → `readonly MappingRow[]` | No arguments. Returns 23 inert mapping rows inside a `Result`; does not perform carrier conversion. |
| `federationMappingIdentity()` → `string` | No arguments. Returns the tagged SHA-256 of the canonical mapping rows in index order. |
| `terminalCommitment(envelope: FederationEnvelope)` → `string` | Compute the tagged terminal commitment. |
| `verifyCommitment(envelope: FederationEnvelope, context: FederationContext)` → `ReceiptFact` | Verify a signature and terminal commitment against receiver context. Returns task identity, terminal state, tagged commitment, and the verified issuer when using issuer-scoped keys. |
| `fromA2aCarrier(carrier: A2aCarrier \| JsonValue)` → `FederationEnvelope` | Bound the complete carrier and validate its reconstructed envelope. |
| `toA2aCarrier(envelope: FederationEnvelope)` → `A2aCarrier` | Encode native task members and federation metadata. |
| `fromMcpCarrier(carrier: McpCarrier \| JsonValue)` → `FederationEnvelope` | Bound the complete carrier and validate its reconstructed envelope. |
| `toMcpCarrier(envelope: FederationEnvelope)` → `McpCarrier` | Encode native task members and federation metadata. Unsupported state mappings deny. |
| `verifyPackageContents(root: string, distribution: PackageDistribution, expected: unknown)` → `true` | Installed package root, `"hex"` or `"npm"`, and the corresponding checksum from the trusted release manifest. Checks covered file paths and bytes. |
| `loadCorpus(files: ReadonlyMap<string, Uint8Array>, options: {priorCensus?: boolean} = {})` → `Corpus` | Paths relative to corpus root, including index/data/cases. Integrity-checks the set. `priorCensus` defaults to `false`; `true` permits an earlier census, without establishing release certification. Returns an in-memory handle. |
| `runCorpus(value: Corpus)` → `readonly (readonly CaseResult[])[]` | Handle returned by this package instance's loader. Nested arrays group file results; flatten them for per-case `caseId`/`agree`. |
| `buildReport(value: Corpus, results: readonly (readonly CaseResult[])[])` → `Report` | Same handle plus run results. Returns aggregate totals, `agreement`, and `exit_status`. A disagreement is a successful report value with `agreement: false`. |
| `buildResultsDocument(value: Corpus)` → `ResultsDocument` | Executes projections for the loaded corpus. Returns an object containing format, digests, and per-case rows. It does not serialize bytes or write a file. Use the CLI's `--results` for canonical output. |

Decoder `Bounds` has eight optional tighten-only keys: `bytes`, `depth`, `members`, `items`, `nodes`, `string`, `key`, and `number_lexeme`. These are input parsing limits, distinct from the thirteen operational/protected fields of `BoundSet`. For example, `decodeCheckedBlueprint(bytes, {bounds: {depth: 32}})`; placing `depth` outside `bounds` does not configure it.

The compiled registry contains the active Procedure registration and the
active and deprecated federation registrations. For host-owned entries, see
[extensions](../topics/protocol/extensions.md). Older APIs and evidence
shapes are listed in the [upgrading guide](../how-to/upgrading.md).

### Root data types

| Types | Use |
|---|---|
| `JsonValue`, `ProtocolError`, `Result<T>`, `ErrorCode`, `PredicateInput` | Plain JSON, closed denial codes, subject paths, result union and named predicate inputs. |
| `Bounds`, `CeilingKey`, `DecodeOptions` | Decoder and encoder ceilings and decoder options. |
| `BlueprintDraft`, `DeploymentDraft`, `CheckedBlueprint`, `CheckedDeployment`, `ArtifactSnapshot` | Authored values, checked handles and snapshot facts. |
| `PublicKey`, `ScopedKey`, `SignatureTarget`, `ParsedSignature`, `VerifiedSignature`, `SignerRequirement` | Raw keys, their purpose and scope, and parsed or verified facts. |
| `StrictSupport`, `StrictOutcome`, `SemanticRule`, `ExtensionRule`, `ExtensionFact`, `ExtensionNotice`, `EligibilityFact` | Host support and the comparisons made during negotiation. |
| `ImportPolicy`, `ReleaseRule`, `ImportInputs`, `TimeLimits`, `ImportSkip`, `SkipKey` | Stable rules and the current import inputs and acknowledgments. |
| `ArtifactLifecycle`, `KeyLifecycle`, `LifecycleSnapshot`, `LifecycleFacts` | Lifecycle inputs and comparisons. |
| `BuildIdentity`, `BindingObservation`, `InstalledBuilds`, `RecoveryObservation`, `RecoveryFacts` | Host observations and checked recovery facts. |
| `BindingInputs`, `BindingFacts`, `OperationBinding`, `CompatibilityInputs`, `CompatibilityFacts` | Standalone binding and installed inventory checks. |
| `ProcedureInventory`, `ProcedureInventoryInputs`, `ProcedureInventoryFacts`, `ProcedureFacts` | Scoped Procedure observations, context and results. |
| `CheckedImport`, `ImportScope`, `ArtifactIdentity`, `ImportEvidence`, `ImportHostFact` | Checked import handle, retained identity and typed facts. |
| `Call`, `CallContext`, `CallFacts`, `RunUse`, `RunStep`, `RunFacts`, `ModelCall`, `ModelCallFacts` | Call phases and run and model limits. |
| `Classification`, `Cost`, `BoundSet`, `Sources`, `Clamp`, `Intersection` | Bound values, sources and narrowing evidence. |
| `FederationEnvelope`, `FederationContext`, `ReceiptFact`, `PriorReceipt`, `TerminalState`, `MappingRow`, `A2aCarrier`, `McpCarrier` | Federation codecs, mapping and receiver facts. |
| `PackageDistribution`, `Corpus`, `CaseResult`, `Report`, `ResultsDocument` | Installed package distribution, corpus handle and conformance projections. |

Use a default branch for unfamiliar notice and evidence identifiers. The
frozen `KNOWN_*` constants name known values. The [error guide](../how-to/handling-errors.md)
shows the exhaustive switch for the closed error codes.

### Decode an envelope

For an envelope, use the packaged sample and save the following as `envelope.mts`, type-check it, and run `node envelope.mts`:

```ts
import { readFileSync } from "node:fs";
import { decodeFederationEnvelope } from "@agent-blueprint-protocol/verifier";
const result = decodeFederationEnvelope(readFileSync(new URL("./dist/examples/federation-envelope.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
if (!result.ok) throw new Error(result.error.code);
console.log(result.value.kind, result.value.contentDigest); // federation null
```


### Check an installed package

Save this as `verify-package.mts` and run
`node verify-package.mts /path/to/release-manifest.json /path/to/target-package`. Use the manifest from
the GitHub release for the intended version and authenticate it before the
offline check. To inspect an untrusted installation, load the verifier from
a separate trusted installation and pass the root of the package under
inspection explicitly. [Release asset verification](../how-to/verifying-releases.md)

<!-- fragment -->
```ts
import { readFileSync } from "node:fs";
import { verifyPackageContents } from "@agent-blueprint-protocol/verifier";

const [manifestPath, root] = process.argv.slice(2);
if (!manifestPath || !root) {
  throw new Error("Pass the trusted release manifest and the target npm package root");
}
const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const result = verifyPackageContents(root, "npm", manifest.package_checksums.npm);
if (!result.ok) throw new Error(result.error.code);
```

The check reads the root only when called. It covers the npm payload,
including compiled JavaScript, declarations, and corpus files. The embedded
release metadata and history are excluded. A covered file change, addition
or removal returns `digest_mismatch` with subject
`["package_checksums", "npm"]`.

This one-file example uses a fixed checksum. The packaged examples gate
runs it through the installed npm verifier.

```ts
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { verifyPackageContents } from "@agent-blueprint-protocol/verifier";

const root = mkdtempSync(join(tmpdir(), "abp-contents-"));
try {
  writeFileSync(join(root, "example.txt"), "ABP\n");
  const expected = "sha-256:M4cGieBSz1jxNLFK8lcDpx_hSwJjNav2eROx5_fXG60";
  const result = verifyPackageContents(root, "npm", expected);
  if (!result.ok) throw new Error(result.error.code);
} finally {
  rmSync(root, { recursive: true, force: true });
}
```

### Load and run a corpus in memory

Save as `corpus.mts`, type-check it, and run `node corpus.mts`. It reads the installed package's corpus and prints `true true`. The argument mismatch comes from the [host invocation example](../how-to/host-integration.md). All file I/O here is explicit caller code.

```ts
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { loadCorpus, runCorpus, buildReport, buildResultsDocument } from "@agent-blueprint-protocol/verifier";
const root = fileURLToPath(new URL("./dist/corpus", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json")));
const files = new Map<string, Uint8Array>();
function walk(dir: string): void {
  for (const entry of readdirSync(dir, {withFileTypes: true})) {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) walk(path);
    else if (entry.isFile()) files.set(relative(root, path).split(sep).join("/"), readFileSync(path));
    else throw new Error("Expected regular package files");
  }
}
walk(root);
const loaded = loadCorpus(files); // {priorCensus: false} by default
if (!loaded.ok) throw new Error(loaded.error.code);
const run = runCorpus(loaded.value);
if (!run.ok) throw new Error(run.error.code);
const report = buildReport(loaded.value, run.value);
if (!report.ok) throw new Error(report.error.code);
const document = buildResultsDocument(loaded.value);
if (!document.ok) throw new Error(document.error.code);
const mismatch = document.value.results.find(row => row.id === "schema-validate-binding-arguments-mismatch");
assert.deepEqual(mismatch?.result, {verdict: "invalid", code: "invalid_type"});
console.log(report.value.agreement, document.value.results.length === run.value.flat().length);
```

To write canonical results, use `npx @agent-blueprint-protocol/verifier@1.7.0-rc.1 --results --corpus node_modules/@agent-blueprint-protocol/verifier/dist/corpus > results.json`. `JSON.stringify(document.value)` produces JSON but is not a canonical-byte guarantee.

## Upgrading

See [Upgrading](../how-to/upgrading.md) for earlier deep imports and release
pins, and [Compatibility](../topics/releases/stability.md) for supported
runtimes and stable contracts.

## Next steps

- [Quickstart](quickstart.md)
- [Conformance guide](../how-to/conformance.md)
- [Glossary](../topics/protocol/glossary.md)
- [Protocol specification](../../spec/protocol.md)
