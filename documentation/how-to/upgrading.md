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
