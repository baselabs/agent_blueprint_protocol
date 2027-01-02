# Upgrading

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide to upgrade from the last public release in the
[changelog](../../CHANGELOG.md), or to move a consumer on the older 0.8
line to the current package APIs.
Compare the installed release identities before carrying verification
results forward.

## Select package versions

The protocol uses separate version values for separate contracts:

- **Protocol revision** identifies the artifact vocabulary and wire rules.
- **Verification-semantics version** identifies computation over previously certified inputs.
- **Package version** identifies the supported APIs and distribution.
- **Corpus and registry digests** identify the exact conformance cases and extension vocabulary.

The Hex and npm packages carry the same complete version, including prerelease identifiers. To select this exact release in both registries, use this Hex requirement and npm command:

<!-- fragment -->
```elixir
{:agent_blueprint_protocol, "== 1.6.0-rc.1"}
```

Install the exact release from npm:

```sh
npm install @agent-blueprint-protocol/verifier@1.6.0-rc.1
```

Use `~> 1.6.0-rc.1` when later compatible 1.6 patches are acceptable, and use the resolved lockfile version for identity comparisons.

## Release identity

`priv/release-metadata.json` records the package version, verification-semantics version, and current specification, corpus, and registry identities. `priv/release-history.json` carries an append-only row for each manifest-era release. Published identities are immutable; corrections appear in a later release.

## Review verification and release pins

Reverify stored artifacts when moving from an earlier published release.
Update any pinned verification-semantics version and corpus digest. If your
federation receiver checks carrier mapping identity, update its
[pinned mapping](../topics/protocol/federation.md). See the
[changelog](../../CHANGELOG.md) for changes in each release.

Use `npm view @agent-blueprint-protocol/verifier dist-tags` to inspect npm tags.
Use the lockfile version in compatibility and provenance checks.

## Upgrade from the 1.6 candidate

Reverify stored artifacts under verification semantics 6. Update verification
and corpus pins together, and keep old claims attached to the exact released
census that produced them. A candidate version and a protocol revision are
separate choices.

### Move to checked imports

The older calls and their result shapes remain available. The deprecated
calls below lack the listed checks. Move new code to the checked
counterparts and see [host integration](host-integration.md) for the
complete input policy.

| Older Elixir call | Older TypeScript call | Checked counterpart | Omitted by the older call |
|---|---|---|---|
| `Blueprint.decode/2`, `Deployment.decode/2` and facade decoders | `decodeBlueprint`, `decodeDeployment` | `Blueprint.decode_checked/2`, `Deployment.decode_checked/2`; `decodeCheckedBlueprint`, `decodeCheckedDeployment` | Returned views carry no checked snapshot identity and byte-source contract. |
| `Blueprint.from_value/2`, `Deployment.from_value/2` for authored values | Plain artifact view with `canonicalBytes` | `draft/2`, `canonical_bytes/2`, `check/2`; `draftBlueprint`, `draftDeployment`, `canonicalDraftBytes`, `checkBlueprint`, `checkDeployment` | A draft or a re-encoding establishes no received-byte provenance. `from_value/2` remains available for computing a producer's digest. |
| `Signature.verify/2` and `Signature.attributes/1` | `verifySignature` | `Signature.verify/3`; `verifyArtifactSignatures` | Detached verification checks a signature entry with flat keys. It leaves the expected purpose, artifact digest and signer scope to the caller. Parsing alone establishes no verification. |
| `Negotiation.negotiate/2` and facade `negotiate/2` | `negotiate` | `Negotiation.negotiate_checked/3`; `negotiateChecked` | Earlier support has no host-required fields or namespaces, per-side semantic rules or eligibility checks. |
| `Deployment.binds?/2` | No equivalent | `Deployment.references_content_digest?/2` | Compares only the linked content digest. It leaves Blueprint ID and release number unchecked. |
| `Deployment.verify_binding/3` | `reconcile` binding stage | `Deployment.verify_checked_binding/3`; `verifyCheckedBinding` | Older binding lacks typed per-operation schema and recovery observations and a fresh exact installed inventory. |
| `Compatibility.verify/2` and facade `verify_compatibility/2` | `verifyCompatibility` | `Compatibility.verify_checked/2` and facade `verify_checked_compatibility/2`; `verifyCheckedCompatibility` | Older inventory has no Deployment digest or observation time and can include extra rows. |
| `Procedure.verify/2` with `Procedure.Inputs` | `verifyProcedure` with `ProcedureInputs` | `Procedure.verify_checked/2`; `verifyCheckedProcedure` | The old shape compares attempt and boundary through individual checks, but has no independent inventory boundary/phase fields or commitment over the scoped inventory. |
| `Reconcile.reconcile/3` and facade `reconcile/3` | `reconcile` | `Reconcile.strict_import/3`; `strictImport` | Older reconciliation can succeed on unsigned artifacts. It does not enforce independent signer requirements, release policy, lifecycle and key validity, a fresh installed inventory or exact acknowledgment of skipped checks. Its Procedure inputs are required when a Manifest declares critical Procedure. |
| `Evidence.build/1` and generic evidence checks | Free-standing `Evidence` object | `Reconcile.evidence/2`; `importEvidence` | An authored result supplies no proof of verifier output or host scope. |

If you still read the older shape, look up each signature by surface
**and** artifact subject. Keep a catch-all for unfamiliar detail. A verified
Blueprint check says nothing about an unsigned Manifest.

<!-- fragment -->
```elixir
Enum.find_value(evidence.checks, :unknown, fn
  %{surface: :signatures, subject: ["deployment"], verified: true,
    detail: %AgentBlueprintProtocol.Evidence.Signatures{key_ids: ids}} -> {:verified_by, ids}
  %{surface: :signatures, subject: ["deployment"], verified: false,
    detail: :no_signatures_present} -> :unsigned
  _ -> nil
end)
```

Retain `scope/1` or `importScope` from the host's own checked import, and
use it to read facts or check a call. These new calls add pre-send and
returned verification, structural run limits, and revision 2 model
limits. The npm package also adds `validateSchemaInstance` and
`evaluatePredicate` for standalone validation.

For the compiled Procedure extension, use `Procedure.namespace/0` and
`procedureNamespace()` to obtain the namespace. Supply the attempt,
boundary and phase independently, and retain the returned inventory
commitment if the host needs that evidence.

### Adjust existing consumers

- **Schema references.** A local `$ref` percent-decodes its URI fragment
  before interpreting JSON Pointer tokens. Encode a literal percent as
  `%25`. For example, a key `rate%20limit` uses
  `#/$defs/rate%2520limit`; `#/$defs/rate%20limit` selects `rate limit`.
- **Report completeness.** A report requires exactly one result for every
  case in the loaded corpus. Missing, duplicate and unknown case results
  give `invalid_type`. Supply the full result groups to `Report.build/2`
  or `buildReport`.
- **Conformance output.** Text projections compare exactly. Base64url
  projections still compare bytes. `--results` writes the result document
  and returns exit 1 when cases disagree. Check the exit status even when
  the output file exists.
- **Empty build inventory.** The npm verifier reports
  `invalid_cardinality` at `["build_identities"]` for an empty Manifest
  build inventory. Update consumers or fixtures that expect an empty path.
- **Canonical output bound.** The encoder applies its byte ceiling during
  output construction. A value whose canonical output exceeds the limit
  gives the byte-ceiling denial even if its input fits the parser budget.
- **Partial binding.** The older reconciliation result no longer marks a
  partial declaration complete. Require the individual completeness,
  recovery, descriptor and freshness checks your application consumes.
- **Revision 2 is opt-in.** Blueprint and Deployment decoders recognize
  revision 2. Declare support explicitly when negotiating it. Revision 1
  artifacts and the Federation TaskEnvelope keep their wire contracts.
  Revision 2 links the adapter schema pair and applies model limits to one
  call. See the [protocol specification](../../spec/protocol.md).

The published documentation uses the library layout under `documentation/`.
Update links to the moved [Livebooks](../tutorials/livebooks/abp-walkthrough.livemd)
and use the scoped Hex tag for current source links.

## Replay identity

For identity comparisons across releases, keep the protocol fields separate from release metadata:

| Identity | Fields | Comparison |
| --- | --- | --- |
| Replay identity | `manifest_version`, `verification_semantics_version`, `protocol_revision`, `registry_digest`, `blueprint_digest`, `deployment_digest`, `effective_bounds`, and consumer adapter, product-build, and authority identities | Compare for equality. |
| Provenance metadata | `package_version`, `corpus_digest`, and `spec_digest` | Record as release context; do not use as replay-identity equality fields. |

Releases with the same `verification_semantics_version` and unchanged registry census certify equivalent outcomes for the released cases. A semantics-version change marks changed computation. A registry digest change calls for a deliberate re-pin because the known extension vocabulary changed.

See [compatibility](../topics/releases/stability.md) for supported runtime
and compiler floors and stable API contracts.

## Move a 0.8 consumer to the package root

Replace deep imports using this table.

| Previous import and symbol | Package-root export |
| --- | --- |
| `dist/verifier/blueprint.js`: `decode` | `decodeBlueprint` |
| `dist/verifier/deployment.js`: `decode` | `decodeDeployment` |
| `dist/verifier/federation.js`: `decode` | `decodeFederationEnvelope` |
| Artifact modules: `canonicalBytes` | `canonicalBytes` |
| `dist/verifier/negotiation.js`: `negotiate` | `negotiate` |
| `dist/verifier/bounds_algebra.js`: `intersect` | `intersect` with a `Sources` object |
| `dist/verifier/compatibility.js`: `verify` | `verifyCompatibility` |
| `dist/verifier/signature.js`: `verify` | `verifySignature` |
| `dist/verifier/corpus.js`: `load` | `loadCorpus` |
| `dist/verifier/runner.js`: `run` | `runCorpus` |
| `dist/verifier/report.js`: `build` | `buildReport` with `(corpus, results)` returns the aggregate report as a `Result<Report>`. |
| `dist/verifier/report.js`: `toBytes` | No package-root byte encoder. Use `npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 --corpus <dir> > report.json` for canonical aggregate-report bytes. |

`buildResultsDocument(corpus)` builds the separate per-case results document, not the aggregate report. `JSON.stringify(report.value)` is JSON but does not guarantee canonical report bytes.

Read TypeScript results by checking the `ok` discriminant. On success,
access `value`. On denial, read `error.code` and `error.subject`.

<!-- fragment -->
```ts
import { decodeBlueprint } from "@agent-blueprint-protocol/verifier";

const result = decodeBlueprint(bytes);
if (result.ok) useBlueprint(result.value);
else rejectCode(result.error.code, result.error.subject);
```

- Match Elixir denials as `{:error, %AgentBlueprintProtocol.Error{}}` and use
  their `code` and `subject`. See [handling errors](handling-errors.md).
- Read typed evidence and preserve both artifact subjects. See
  [reading evidence](reading-evidence.md).
- Compare the verified signature's purpose and digest with the intended
  subject. See [compose and sign](compose-and-sign.md).
- Supply host registrations, held schemas, thirteen host bounds, trusted
  keys, and independent observations. See [host integration](host-integration.md).
- Use the active federation namespace for new output. If you edit a
  signed artifact, recompute its digest and signatures. Rebuild any
  Manifest whose Blueprint digest changed. See [federation](../topics/protocol/federation.md).

## Next steps

- [Compatibility](../topics/releases/stability.md)
- [Conformance guide](conformance.md)
