# TypeScript guide

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for TypeScript developers integrating the verifier. You will install the ESM package, decode an [artifact](../topics/protocol/glossary.md), inspect typed errors, reconcile the shipped examples, verify a signature, and run the CLI.

## Prerequisites

Use a supported [Node.js version](../topics/releases/stability.md). The package is ESM-only and has no runtime dependencies. It exports the package root and `package.json`. Importing the library does not run the CLI or access the filesystem. Public byte inputs use `Uint8Array`, and the public types work without Node global declarations.

## Install and decode

In a new working directory, run `npm init -y` and use the [pinned install command](../../README.md). The package ships the canonical samples under `dist/examples/`.

Save the following block as `verify.mjs`, then run `node verify.mjs`. It prints `valid`.

```js
import { readFileSync } from "node:fs";
import { decodeBlueprint } from "@agent-blueprint-protocol/verifier";

const result = decodeBlueprint(readFileSync(new URL("./dist/examples/echo-blueprint.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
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
import { decodeBlueprint } from "@agent-blueprint-protocol/verifier";

const result = decodeBlueprint('{"unknown":true}');
if (result.ok) throw new Error("Expected a denial");
console.log(result.error.code); // unknown_member
```

For exhaustive handling of the closed `ErrorCode` union, see
[Handle typed errors](../how-to/handling-errors.md).

## Reconcile the shipped examples

Save this as `reconcile.mts`, then type-check it and run `node reconcile.mts`. It reads the two packaged samples, checks descriptor coverage and replacement, and prints `true`. The example copies pins into a fixture inventory. Real hosts observe tools independently and supply their own limits. See the [host integration guide](../how-to/host-integration.md).

```ts
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import {
  decodeBlueprint,
  decodeDeployment,
  reconcile,
  type BoundSet,
  type Inputs,
  type Support,
} from "@agent-blueprint-protocol/verifier";

const blueprint = decodeBlueprint(readFileSync(new URL("./dist/examples/echo-blueprint.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
const deploymentBytes = readFileSync(new URL("./dist/examples/echo-deployment.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json")));
const deployment = decodeDeployment(deploymentBytes);
if (!blueprint.ok) throw new Error(blueprint.error.code);
if (!deployment.ok) throw new Error(deployment.error.code);

const support: Support = {
  revisions: new Set([1]),
  coreFields: new Set(),
  registry: {},
  schemas: {},
};
const hostBounds: BoundSet = {
  max_attempts: 3,
  max_concurrency: 2,
  max_cost: { amount: 1000, currency: "USD" },
  max_depth: 8,
  max_descendants: 64,
  max_elapsed_ms: 60000,
  max_fan_out: 4,
  max_tokens: 100000,
  classification_ceiling: { ordinal: "internal", markers: [] },
  disclosure_ceiling: "summary",
  effect_impact_ceiling: "ordinary",
  authority_trait: "none",
  approval_trait: "none",
};
const inputs: Inputs = {
  hostBounds,
  support,
  keys: [],
  protectedClamp: "acknowledge",
  observations: { now: null, maxAttestationAgeMs: null, observed: {} },
};
const result = reconcile(blueprint.value, deployment.value, inputs);
if (!result.ok) throw new Error(result.error.code);

const manifest: { tool_bindings: { logical_operation: string; descriptor_digest: string }[] } =
  JSON.parse(deploymentBytes.toString("utf8"));
const [first] = manifest.tool_bindings;
if (!first) throw new Error("Expected a tool binding in the fixture");
const inventory = Object.fromEntries(
  manifest.tool_bindings.map(binding => [binding.logical_operation, binding.descriptor_digest])
);
const fresh = { now: "2026-08-20T00:00:01Z", maxAttestationAgeMs: 1000 };
for (const observed of [{}, { [first.logical_operation]: first.descriptor_digest }]) {
  const partial = reconcile(blueprint.value, deployment.value, {
    ...inputs, observations: { ...fresh, observed },
  });
  if (!partial.ok) throw new Error(partial.error.code);
  const binding = partial.value.checks.find(check => check.surface === "bind");
  assert.equal(binding?.verified, false);
  assert.ok(partial.value.not_verified.includes("binding_descriptors"));
}

const replacement = "sha-256:" + createHash("sha256").update("replacement descriptor").digest("base64url");
const replaced = reconcile(blueprint.value, deployment.value, {
  ...inputs, observations: {
    ...fresh, observed: { ...inventory, [first.logical_operation]: replacement },
  },
});
assert.equal(replaced.ok ? "valid" : replaced.error.code, "binding_descriptor_mismatch");
console.log(result.value.not_verified.includes("signature_time_validity")); // true
```

## Verify procedure identity

Check `procedureSchema().ok` and add its `value` to negotiation support
under `io.github.baselabs/procedure`. Check `procedureDocumentCommitment(document).ok`
and use its `value` as the document key. Pass the host's `ProcedureInputs` to
`verifyProcedure(deployment, inputs)` or as `options.procedure` to reconcile.
The [procedure identity guide](../topics/protocol/procedure-identity.md)
defines the inventory, accepted profiles, and import points.

Save this as `procedure.mts`. It uses the shipped case's separate artifact
and host-input fixtures. The host must provide independent inputs for a real
attempt.

```ts
import { readFileSync } from "node:fs";
import {
  decodeDeployment, verifyProcedure, type ProcedureInputs,
} from "@agent-blueprint-protocol/verifier";

const path = new URL("./dist/corpus/cases/procedure-verify.json",
  import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"));
const { cases } = JSON.parse(readFileSync(path, "utf8")) as {
  cases: { id: string; input: { text: string; inputs: ProcedureInputs } }[];
};
const fixture = cases.find(({ id }) => id === "procedure-configuration");
if (!fixture) throw new Error("Missing procedure fixture");
const { text, inputs } = fixture.input;
const deployment = decodeDeployment(text);
if (!deployment.ok) throw new Error(deployment.error.code);

const result = verifyProcedure(deployment.value, inputs);
if (!result.ok) throw new Error(result.error.code);
const check = result.value.checks.find(c => c.surface === "procedure" && c.subject.length === 0);
const detail = check?.detail;
if (!check?.verified || detail === null || typeof detail !== "object" ||
    !("import_point" in detail) || detail.import_point !== "before_send") {
  throw new Error("Procedure check must return the before_send phase");
}

const missing = verifyProcedure(deployment.value, { ...inputs, documents: {} });
if (missing.ok || missing.error.code !== "binding_incomplete") {
  throw new Error("Expected a missing-document denial");
}
```

## Verify a signature

Save the next block as `signature.mts`, then type-check it and run `node signature.mts`. `verifySignature` accepts a signature entry and the [host](../topics/protocol/glossary.md)'s public keys. This public corpus vector prints `example-signing-key`:

```ts
import {
  verifySignature,
  type JsonValue,
  type PublicKey,
} from "@agent-blueprint-protocol/verifier";

const entry: JsonValue = {
  protected: { alg: "Ed25519", b64: false, crit: ["b64"], kid: "example-signing-key" },
  signature: "peIiqKzhXAcT2X5vvp2YtXxrSfX3ApXtjWL4flmwai-zlFoZqYdV63oKcuTP1wDiRIi61NlD-8vGJM2ze6JACQ",
  signed_attributes: {
    algorithm: "Ed25519",
    content_digest: "sha-256:lSNm0cD67wEL0uy3EFDCBe3TA5FzvO6iCL0W0Db8HMo",
    created_at: "2026-08-23T00:00:00Z",
    key_id: "example-signing-key",
    purpose: "deployment",
  },
};
const key: PublicKey = {
  keyId: "example-signing-key",
  algorithm: "ed25519",
  key: Uint8Array.from([
    165, 209, 133, 92, 105, 214, 159, 224, 214, 44, 215, 98, 216, 253, 170, 13,
    71, 61, 144, 2, 36, 30, 195, 114, 207, 240, 236, 51, 182, 192, 192, 163,
  ]),
};
const checked = verifySignature(entry, [key]);
if (!checked.ok) throw new Error(checked.error.code);
console.log(checked.value.keyId); // "example-signing-key"
```

Standalone signature verification returns attributes. Compare `purpose` and `contentDigest` with the intended artifact; the call takes no expected-artifact argument. Reconciliation also compares each verified digest with its artifact. A returned creation time is signed data, not an independently verified clock.

## Member vocabularies

`blueprintMembers(1)`, `deploymentMembers(1)`, and `federationMembers(1)` return
sorted names from the same tables as their decoders: 18 Blueprint Core members,
19 Deployment Manifest members, and 23 Federation TaskEnvelope members. Revision
1 is supported. Other integer revisions return `protocol_revision_unsupported`
with subject `["protocol_revision"]`; non-integers return `invalid_type` with
an empty subject.

A host supporting every core field declares the union of the Blueprint and
Deployment vocabularies; declare only fields the host actually supports. The
federation vocabulary is separate:

```ts
import { blueprintMembers, deploymentMembers, federationMembers, type Support } from "@agent-blueprint-protocol/verifier";
const blueprint = blueprintMembers(1);
const deployment = deploymentMembers(1);
const federation = federationMembers(1);
if (!blueprint.ok || !deployment.ok || !federation.ok) throw new Error("Unsupported revision");
const support: Support = {
  revisions: new Set([1]),
  coreFields: new Set([...blueprint.value, ...deployment.value]),
  registry: {}, schemas: {},
};
console.log(blueprint.value.length, deployment.value.length, federation.value.length); // 18 19 23
```

## CLI

Run the installed verifier against its embedded corpus:

```sh
npx @agent-blueprint-protocol/verifier@1.6.0-rc.1
```

The command prints an aggregate report. If it exits `2` because the embedded
corpus is unreadable or invalid, restore the package from the registry.
The [CI guide](../how-to/verifying-in-ci.md) describes the exit codes, options,
and the key file for verifying terminal receipts.

## Package-root reference

All functions below return `Result<T>`. On denial, read `error.code` and the value-free `error.subject` path; never read `value` before checking `ok`. Parameters are required unless a default is shown. Read-only types describe data, not permission. The source contracts are [facade.ts](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.6.0-rc.1/verifier/facade.ts) and [index.ts](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.6.0-rc.1/verifier/index.ts).

| Export and signature (outer return is `Result<…>`) | Inputs, defaults, and success value |
|---|---|
| `decodeBlueprint(input: Uint8Array \| string, options: DecodeOptions = {})` → `Blueprint` | Canonical UTF-8 bytes; validates structure, portability, and digest. `options.bounds` tightens decoder ceilings; omitted ceilings use protocol maxima. |
| `decodeDeployment(input: Uint8Array \| string, options: DecodeOptions = {})` → `Deployment` | Same boundary for a Manifest. Does not compare it with a Blueprint or independently check signatures. |
| `decodeFederationEnvelope(input: Uint8Array \| string, options: DecodeOptions = {})` → `FederationEnvelope` | Canonical envelope; checks structure and portability. `contentDigest` is `null`. |
| `blueprintMembers(revision: unknown)` → `readonly string[]` | Sorted Blueprint Core member names for a supported revision. |
| `deploymentMembers(revision: unknown)` → `readonly string[]` | Sorted Deployment Manifest member names for a supported revision. |
| `federationMembers(revision: unknown)` → `readonly string[]` | Sorted Federation TaskEnvelope member names for a supported revision. |
| `canonicalBytes(value: Artifact)` → `Uint8Array` | Encodes the view's JSON `value`. Does not insert a digest or sign edited content. |
| `negotiate(value: Blueprint \| Deployment, options: Support)` → `Negotiated` | Required revision/core-field support, registry, and held schemas. Returns revision, critical and quarantined names, retained optional names, and notices. |
| `intersect(options: Sources)` → `Intersection` | Three total bound sets. `protectedClamp` defaults to `"deny"`; `"acknowledge"` records permitted protected narrowing. Returns `effective` and `clamps`. |
| `widens(candidate: BoundSet, baseline: BoundSet)` → `boolean` | Reports widening. Malformed, incomplete, or incomparable inputs yield `true`. |
| `verifyCompatibility(value: Deployment, observed: Observed)` → `Evidence` | Exact independently observed kind/name/version/digest tuples. Missing, duplicate, or inexact identities deny. |
| `procedureSchema()` → `JsonValue` | Held schema for the compiled procedure namespace. |
| `procedureDocumentCommitment(document: JsonValue)` → `string` | Tagged document digest, used to key the host's document inventory. |
| `verifyProcedure(value: Deployment, inputs: ProcedureInputs)` → `Evidence` | Check the Manifest against the host's per-attempt inputs. |
| `reconcile(blueprint: Blueprint, deployment: Deployment, options: Inputs)` → `Evidence` | Supply host inputs explicitly. Supply `options.procedure` when the Manifest declares the critical procedure extension. |
| `federationMapping()` → `readonly MappingRow[]` | No arguments. Returns 23 inert mapping rows inside a `Result`; does not perform carrier conversion. |
| `federationMappingIdentity()` → `string` | No arguments. Returns the tagged SHA-256 of the canonical mapping rows in index order. |
| `terminalCommitment(envelope: FederationEnvelope)` → `string` | Compute the tagged terminal commitment. |
| `verifyCommitment(envelope: FederationEnvelope, context: FederationContext)` → `ReceiptFact` | Verify a signature and terminal commitment against receiver context. Returns task identity, terminal state, tagged commitment, and the verified issuer when using issuer-scoped keys. |
| `fromA2aCarrier(carrier: A2aCarrier \| JsonValue)` → `FederationEnvelope` | Bound the complete carrier and validate its reconstructed envelope. |
| `toA2aCarrier(envelope: FederationEnvelope)` → `A2aCarrier` | Encode native task members and federation metadata. |
| `fromMcpCarrier(carrier: McpCarrier \| JsonValue)` → `FederationEnvelope` | Bound the complete carrier and validate its reconstructed envelope. |
| `toMcpCarrier(envelope: FederationEnvelope)` → `McpCarrier` | Encode native task members and federation metadata. Unsupported state mappings deny. |
| `verifySignature(entry: JsonValue, keys: readonly PublicKey[])` → `SignedAttributes` | Detached entry and caller-trusted raw Ed25519 public keys. Returns verified algorithm, digest, time, key ID, and purpose. Missing key or failed verification denies. |
| `verifyPackageContents(root: string, distribution: PackageDistribution, expected: unknown)` → `true` | Installed package root, `"hex"` or `"npm"`, and the corresponding checksum from the trusted release manifest. Checks covered file paths and bytes. |
| `loadCorpus(files: ReadonlyMap<string, Uint8Array>, options: {priorCensus?: boolean} = {})` → `Corpus` | Paths relative to corpus root, including index/data/cases. Integrity-checks the set. `priorCensus` defaults to `false`; `true` permits an earlier census, without establishing release certification. Returns an in-memory handle. |
| `runCorpus(value: Corpus)` → `readonly (readonly CaseResult[])[]` | Handle returned by this package instance's loader. Nested arrays group file results; flatten them for per-case `caseId`/`agree`. |
| `buildReport(value: Corpus, results: readonly (readonly CaseResult[])[])` → `Report` | Same handle plus run results. Returns aggregate totals, `agreement`, and `exit_status`. A disagreement is a successful report value with `agreement: false`. |
| `buildResultsDocument(value: Corpus)` → `ResultsDocument` | Executes projections for the loaded corpus. Returns an object containing format, digests, and per-case rows. It does not serialize bytes or write a file. Use the CLI's `--results` for canonical output. |

Decoder `Bounds` has eight optional tighten-only keys: `bytes`, `depth`, `members`, `items`, `nodes`, `string`, `key`, and `number_lexeme`. These are input parsing limits, distinct from the thirteen operational/protected fields of `BoundSet`. For example, `decodeBlueprint(bytes, {bounds: {depth: 32}})`; placing `depth` outside `bounds` does not configure it.

The compiled extension registry contains the active procedure registration and the active and deprecated federation registrations. Supply other namespaces through `Support.registry` with their criticality, lifecycle state, and `schemaDigest`, and pass held schema documents in `Support.schemas`. Hosts cannot change a compiled entry's criticality or schema pin. See [host registration](../topics/protocol/extensions.md).

### Exported data types and constants

This is the complete root type surface, including the `ErrorCode` re-export:

| Types | Use |
|---|---|
| `JsonValue`, `ProtocolError`, `Result<T>`, `ErrorCode` | Plain JSON, closed denial codes, paths, and success/denial union. |
| `Bounds`, `CeilingKey`, `DecodeOptions` | Eight decoder ceilings and their options wrapper. |
| `Artifact`, `Blueprint`, `Deployment`, `FederationEnvelope` | Read-only decoded views with JSON value, canonical bytes, kind, and content digest. |
| `FederationContext`, `ReceiptFact`, `PriorReceipt`, `TerminalState` | Receiver inputs, verified terminal facts, and prior facts for conflict checks. |
| `A2aCarrier`, `McpCarrier` | Native task and metadata fields emitted by each codec. |
| `PublicKey`, `SignedAttributes` | Caller-supplied verification keys and returned signed attributes. |
| `Support`, `Negotiated` | Host negotiation inputs and returned extension facts. |
| `Classification`, `Cost`, `BoundSet`, `Sources`, `Clamp`, `Intersection` | Classification plus markers, integer money, three bound sources, and narrowing evidence. |
| `Observations`, `Observed`, `Inputs`, `ProcedureInputs` | Descriptor/freshness observations, build inventory, and reconciliation inputs. |
| `Check`, `Evidence`, `MappingRow` | Check details, aggregate evidence, and mapping data. |
| `PackageDistribution` | Installed package distribution, `"hex"` or `"npm"`. |
| `Corpus`, `CaseResult`, `Report`, `ResultsDocument` | Loaded handle, per-case agreement, aggregate report, and result projections. |
| `KnownNotice`, `Notice`; `KnownEvidenceSurface`, `EvidenceSurface`; `KnownEvidenceCheckKind`, `EvidenceCheckKind`; `KnownSignatureAlgorithm`, `SignatureAlgorithm`; `KnownSignaturePurpose`, `SignaturePurpose` | Known literals plus open output identifier types. |

`KNOWN_NOTICES`, `KNOWN_EVIDENCE_SURFACES`, `KNOWN_EVIDENCE_CHECK_KINDS`, `KNOWN_SIGNATURE_ALGORITHMS`, and `KNOWN_SIGNATURE_PURPOSES` are frozen objects of known output names. They are not exhaustive lists for all of 1.x. Use a default branch for future identifiers and detail shapes.

### Decode, negotiate, compare, and intersect

Save as `inspect.mts`. Type-check it, then run `node inspect.mts` with the installed package. The inventory below is a fixture copied from the example for this demonstration; use independent inventory in an integration.

```ts
import { readFileSync } from "node:fs";
import {
  decodeBlueprint, decodeDeployment, canonicalBytes, negotiate, intersect,
  verifyCompatibility, federationMapping, type BoundSet, type Observed,
} from "@agent-blueprint-protocol/verifier";

const bp = decodeBlueprint(readFileSync(new URL("./dist/examples/echo-blueprint.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))), {bounds: {depth: 32}});
const dep = decodeDeployment(readFileSync(new URL("./dist/examples/echo-deployment.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
if (!bp.ok) throw new Error(bp.error.code);
if (!dep.ok) throw new Error(dep.error.code);
const bytes = canonicalBytes(bp.value);
if (!bytes.ok) throw new Error(bytes.error.code);
const negotiated = negotiate(bp.value, {
  revisions: new Set([1]), coreFields: new Set(), registry: {}, schemas: {},
});
if (!negotiated.ok) throw new Error(negotiated.error.code);
const host: BoundSet = {
  max_attempts: 2, max_concurrency: 2, max_cost: {amount: 1000, currency: "USD"},
  max_depth: 8, max_descendants: 64, max_elapsed_ms: 60000, max_fan_out: 4,
  max_tokens: 100000, classification_ceiling: {ordinal: "internal", markers: []},
  disclosure_ceiling: "none", effect_impact_ceiling: "ordinary",
  authority_trait: "none", approval_trait: "none",
};
const narrowed = intersect({blueprint: {...host, max_attempts: 3}, deployment: host, host});
if (!narrowed.ok) throw new Error(narrowed.error.code);
const manifest = JSON.parse(readFileSync(new URL("./dist/examples/echo-deployment.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json")), "utf8"));
const observed: Observed = {identities: manifest.build_identities};
const compatible = verifyCompatibility(dep.value, observed);
if (!compatible.ok) throw new Error(compatible.error.code);
const mapping = federationMapping();
if (!mapping.ok) throw new Error(mapping.error.code);
console.log(negotiated.value.protocolRevision, narrowed.value.effective.max_attempts, mapping.value.length);
// 1 2 23
```

For an envelope, use the packaged sample and save the following as `envelope.mts`, type-check it, and run `node envelope.mts`:

```ts
import { readFileSync } from "node:fs";
import { decodeFederationEnvelope } from "@agent-blueprint-protocol/verifier";
const result = decodeFederationEnvelope(readFileSync(new URL("./dist/examples/federation-envelope.json", import.meta.resolve("@agent-blueprint-protocol/verifier/package.json"))));
if (!result.ok) throw new Error(result.error.code);
console.log(result.value.kind, result.value.contentDigest); // federation null
```

### Read JSON evidence details

Elixir detail structs become JSON objects in the npm API. Signature detail is `{key_ids: string[]}` or the string `"no_signatures_present"`. Binding detail is `{checked: string[], not_verified: string[]}`. A clamp detail has `field`, `class`, `unit`, `requested`, `effective`, `source`, and `acknowledged`; its public typed counterpart is `Clamp`.

Save as `details.mts`. Type-check it and run `node details.mts`; it prints `true`. Use `signatureSummary` separately for each artifact subject in real evidence.

```ts
import type { Check, JsonValue } from "@agent-blueprint-protocol/verifier";
function object(value: JsonValue): value is {readonly [key: string]: JsonValue} {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
function strings(value: JsonValue | undefined): value is readonly string[] {
  return Array.isArray(value) && value.every(item => typeof item === "string");
}
function signatureSummary(check: Check): string {
  const d = check.detail;
  if (check.surface !== "signatures") return "unknown";
  if (!check.verified && d === "no_signatures_present") return "not verified";
  if (check.verified && object(d) && strings(d.key_ids)) return d.key_ids.join(", ");
  return "unknown";
}
function detailSummary(check: Check): JsonValue {
  const d = check.detail;
  switch (check.surface) {
    case "signatures": return signatureSummary(check);
    case "bind":
      if (object(d) && strings(d.checked) && strings(d.not_verified)) {
        return {checked: d.checked, skipped: d.not_verified, verified: check.verified};
      }
      return "unknown";
    case "bounds":
      if (object(d) && typeof d.field === "string" &&
          (d.class === "operational" || d.class === "protected") &&
          typeof d.unit === "string" && (d.source === "host" || d.source === "deployment") &&
          typeof d.acknowledged === "boolean" && d.requested !== undefined && d.effective !== undefined) {
        return {field: d.field, requested: d.requested, effective: d.effective};
      }
      return "unknown";
    default: return "unknown";
  }
}
const checks: readonly Check[] = [
  {surface: "signatures", subject: ["blueprint"], verified: true, detail: {key_ids: ["producer-key-1"]}},
  {surface: "signatures", subject: ["deployment"], verified: false, detail: "no_signatures_present"},
  {surface: "bind", subject: ["deployment"], verified: false,
    detail: {checked: ["release_binding", "binding_completeness", "effect_recovery"],
      not_verified: ["binding_descriptors", "binding_staleness"]}},
  {surface: "bounds", subject: ["max_attempts"], verified: true,
    detail: {field: "max_attempts", class: "operational", unit: "count", requested: 3,
      effective: 2, source: "host", acknowledged: false}},
  {surface: "future_surface", subject: [], verified: false, detail: {}},
];
const summaries = ["blueprint", "deployment"].map(artifact => {
  const check = checks.find(c => c.surface === "signatures" && c.subject.length === 1 && c.subject[0] === artifact);
  return [artifact, check ? detailSummary(check) : "unknown"];
});
const allDetails = checks.map(detailSummary); // Includes binding, clamp, and unknown branches.
console.log(summaries[1]?.[1] === "not verified" && allDetails[4] === "unknown"); // true
```

This fixture shows a mixed signed/unsigned pair. The global `signatures` entry in `not_verified` means at least one relevant subject remains unverified. Preserve both `surface` and `subject` when looking up canonical, digest, structure, portability, or negotiation checks too.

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

To write canonical results, use `npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 --results --corpus node_modules/@agent-blueprint-protocol/verifier/dist/corpus > results.json`. `JSON.stringify(document.value)` produces JSON but is not a canonical-byte guarantee.

## Upgrading

See [Upgrading](../how-to/upgrading.md) for earlier deep imports and release
pins, and [Compatibility](../topics/releases/stability.md) for supported
runtimes and stable contracts.

## Next steps

- [Quickstart](quickstart.md)
- [Conformance guide](../how-to/conformance.md)
- [Glossary](../topics/protocol/glossary.md)
- [Protocol specification](../../spec/protocol.md)
