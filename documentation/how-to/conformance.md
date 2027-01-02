# Conformance guide

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for implementers of another Agent Blueprint Protocol verifier. You will obtain the [conformance corpus](../topics/protocol/glossary.md), interpret its cases, write an execution adapter, and publish a reproducible conformance claim.

## Get the corpus

The [Hex package](https://hex.pm/packages/agent_blueprint_protocol) includes the corpus under `priv/conformance/`. In an installed Elixir project, find it at `Application.app_dir(:agent_blueprint_protocol, "priv/conformance")`.

The npm package includes the same files under `node_modules/@agent-blueprint-protocol/verifier/dist/corpus/`. The [release asset](https://github.com/baselabs/agent_blueprint_protocol/releases/download/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/verifier-1.7.0-rc.1.tar.gz) stores them under `conformance/`.

## Case format and schemas

The [runner contract](../../spec/conformance/runner.md) defines corpus integrity, input dispatch, expected projections, and results. The [execution protocol](../../spec/conformance/execution.md) defines the process exchange.

The corpus index is `index.json`. Its schema is [`index.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/index.schema.json). It lists the case files and data files, their hashes, the case totals, and the corpus and registry identities.

Each `cases/*.json` file uses [`case-file.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/case-file.schema.json). A case contains an `id`, `surface`, `class`, `input`, and `expected` value. Each case also validates against its surface schema:

- `base64url.decode`: [`base64url-decode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/base64url-decode.schema.json)
- `blueprint.decode`: [`blueprint-decode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/blueprint-decode.schema.json)
- `bounds.new`: [`bounds-new.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/bounds-new.schema.json)
- `bounds_algebra.intersect`: [`bounds_algebra-intersect.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/bounds_algebra-intersect.schema.json)
- `canonicalization.encode`: [`canonicalization-encode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/canonicalization-encode.schema.json)
- `compatibility.verify`: [`compatibility-verify.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/compatibility-verify.schema.json)
- `deployment.decode`: [`deployment-decode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/deployment-decode.schema.json)
- `digest.tagged`: [`digest-tagged.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/digest-tagged.schema.json)
- `extension.resolve`: [`extension-resolve.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/extension-resolve.schema.json)
- `federation.decode`: [`federation-decode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/federation-decode.schema.json)
- `federation.verify_commitment`: [`federation-verify_commitment.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/federation-verify_commitment.schema.json)
- `json.decode`: [`json-decode.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/json-decode.schema.json)
- `negotiation.negotiate`: [`negotiation-negotiate.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/negotiation-negotiate.schema.json)
- `portability.scan`: [`portability-scan.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/portability-scan.schema.json)
- `predicate`: [`predicate.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/predicate.schema.json)
- `procedure.verify`: [`procedure-verify.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/procedure-verify.schema.json)
- `reconcile`: [`reconcile.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/reconcile.schema.json)
- `schema.validate_instance`: [`schema-validate_instance.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/schema-validate_instance.schema.json)
- `signature.verify`: [`signature-verify.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/signature-verify.schema.json)

The successful reconcile projection also uses [`evidence.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/evidence.schema.json); its support object uses [`support.schema.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/support.schema.json). The normative directory contains [the complete conformance schemas](https://github.com/baselabs/agent_blueprint_protocol/tree/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance).

The current corpus contains 766 cases. Keep the identity of the exact
corpus you run with its output and claim. Earlier results remain tied to
their own census.

## Write an execution adapter

An [execution adapter](../topics/protocol/glossary.md) reads one JSON object per line from standard input and writes one JSON response per line. It first answers the handshake with the same protocol, version, corpus digest, and registry digest. It then handles requests in order. A response contains the request `id` and the complete result projection for that case.

The following transcript was captured while the npm package's harness ran its own `--serve` adapter over its shipped corpus. The handshake request was:

```json
{"corpus_digest":"sha-256:NClk-MPh3jWuEitZxGxikAI43hGe_7bqP9hCrbNdqSI","protocol":"agent-blueprint-protocol-conformance-execution","registry_digest":"sha-256:twXxkjjJ_xwDcZ5I5ef2fGsGYR0meUQ-6gxe2PwOMbI","version":1}
```

The adapter answered:

```json
{"corpus_digest":"sha-256:NClk-MPh3jWuEitZxGxikAI43hGe_7bqP9hCrbNdqSI","protocol":"agent-blueprint-protocol-conformance-execution","registry_digest":"sha-256:twXxkjjJ_xwDcZ5I5ef2fGsGYR0meUQ-6gxe2PwOMbI","version":1}
```

The first case request was:

```json
{"id":"base64url-decode-exact-bound","input":{"base64url":"QQQ"},"surface":"base64url.decode"}
```

The adapter response was:

```json
{"id":"base64url-decode-exact-bound","result":{"decoded":"QQQ","verdict":"valid"}}
```

## Run the external exchange in a terminal

Use a supported [Node.js version](../topics/releases/stability.md) and npm. In a new working directory, install the release and copy its shipped corpus into a named directory:

```sh
npm init -y
npm install @agent-blueprint-protocol/verifier@1.7.0-rc.1
node --input-type=module -e "import fs from 'node:fs'; fs.cpSync('node_modules/@agent-blueprint-protocol/verifier/dist/corpus', 'conformance', {recursive: true});"
npx @agent-blueprint-protocol/verifier@1.7.0-rc.1 conformance run --corpus ./conformance --results results.json -- node node_modules/@agent-blueprint-protocol/verifier/dist/kit/cli.mjs --serve --corpus ./conformance
node --input-type=module -e "import fs from 'node:fs'; const r=JSON.parse(fs.readFileSync('results.json','utf8')); console.log(r.format, r.results.length);"
```

The adapter command after `--` is started directly without a shell. A Windows `.cmd` or `.bat` launcher must be run through its interpreter, such as `cmd.exe /c`. The installed package command above uses `node` so the same adapter command runs on Linux, macOS, and Windows. If the adapter cannot be started, the harness names the startup failure and exits `18` (`early_exit`).

The harness performs the handshake and all request/response exchanges against the shipped adapter. It writes canonical `results.json` only after all expected responses and a clean adapter exit (a disagreement can still produce results, then exits nonzero). The inspection prints `agent-blueprint-protocol-conformance-results 766` for this release. Adapter stdout is reserved for protocol lines; diagnostics go to stderr. With `--results`, the harness writes the document to the file and reports `harness: agreement` on stderr. Do not redirect diagnostics into results.

Rerun with all claim metadata to produce an unsigned claim. These generic labels describe this demonstration; replace them with your implementation's actual source revision, version, platform, and run date when making your own claim:

```sh
npx @agent-blueprint-protocol/verifier@1.7.0-rc.1 conformance run --corpus ./conformance --results results.json --claim claim.json --implementation example-verifier --implementation-version 1 --source https://github.com/baselabs/agent_blueprint_protocol/tree/baselabs_agent_blueprint_protocol-v1.7.0-rc.1 --platform "$(node -p '"node-"+process.versions.node+"-"+process.platform')" --date "$(node -p 'new Date().toISOString().slice(0,10)')" -- node node_modules/@agent-blueprint-protocol/verifier/dist/kit/cli.mjs --serve --corpus ./conformance
node --input-type=module -e "import fs from 'node:fs'; const c=JSON.parse(fs.readFileSync('claim.json','utf8')); console.log(c.format, c.implementation, c.results_digest);"
```

The claim identifies the implementation, corpus, registry, and exact results bytes. It is unsigned and does not establish how the implementation computed its answers. Keep the results, claim, command, and source revision together. To test another implementation, replace the command after `--` with its adapter; that adapter must implement the documented execution protocol.

Exit `0` means agreement. Exit `2` is usage, corpus, or claim-input failure; `3` is an internal error; `10` to `19` identify exchange failures or disagreement. Treat every nonzero value, including an unfamiliar future value, as failure; see the [CI exit table](verifying-in-ci.md). Remove the copied corpus and generated results/claim when their scope ends, or retain them deliberately as your conformance deliverables.

## Read and compare results

A [results document](../topics/protocol/glossary.md) contains `format`, `corpus_digest`, `registry_digest`, and one `id`, `surface`, and `result` object per case. The harness writes it to the path given by `--results`. The release-certified document is [`certified-results.json`](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/certified-results.json). For the release corpus, the harness compares each complete projection with that document. A successful run exits `0` and writes `harness: agreement` to standard error.

## Publish a claim

The terminal walkthrough above shows every required flag. After a successful run, provide `--claim`, `--implementation`, `--implementation-version`, `--source`, `--platform`, and `--date` to the harness. The [claim schema](https://github.com/baselabs/agent_blueprint_protocol/blob/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance/claim.schema.json) defines the claim document. Publish the claim with the results document, source revision, and command used to run the adapter.

## What a pass establishes

The expected answers are public, so a pass does not establish how an implementation produced its output. The corpus covers only its listed cases. A pass says nothing about [host](../topics/protocol/glossary.md) behavior.

## Next steps

- [Quickstart](../tutorials/quickstart.md)
- [TypeScript guide](../tutorials/typescript.md)
- [Protocol specification](../../spec/protocol.md)
- [Conformance schemas](https://github.com/baselabs/agent_blueprint_protocol/tree/baselabs_agent_blueprint_protocol-v1.7.0-rc.1/spec/conformance)
