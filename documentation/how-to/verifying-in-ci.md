# Verify in CI

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide to add verification to a consumer pipeline. Check installed
release files, project artifacts, or agreement with the conformance corpus.

## Check an installed package

Get `release-manifest.json` from the GitHub release for the installed version
and authenticate it as part of your release verification. Keep that copy
with your build inputs. The contents check then runs offline. Run it from a
trusted verifier installation when inspecting a package you suspect has
changed. [Release asset verification](verifying-releases.md)

For a Hex dependency, use the installed package directory that contains its
`mix.exs` and `priv/` files. Save this as `verify-package.exs` and run it with
`mix run verify-package.exs /path/to/release-manifest.json /path/to/agent_blueprint_protocol`.

<!-- fragment -->
```elixir
[manifest_path, root] = System.argv()
manifest = manifest_path |> File.read!() |> :json.decode()
expected = get_in(manifest, ["package_checksums", "hex"])
:ok = AgentBlueprintProtocol.PackageContents.verify(root, :hex, expected)
```

The checksum covers the paths and bytes shipped in the package payload.
The embedded release metadata, release history, and Hex installation
records are excluded. A covered file change, addition or removal returns
`:digest_mismatch` with subject `["package_checksums", "hex"]`. The subject
names the checksum field and registry, so CI can report the failing check
without printing a local path. [npm example](../tutorials/typescript.md)

The example below uses a one-file tree and its fixed checksum. The
packaged examples gate runs it through the installed Elixir verifier.

```elixir
root = Path.join(System.tmp_dir!(), "abp-contents-#{Base.encode16(:crypto.strong_rand_bytes(8))}")
File.mkdir!(root)
try do
  File.write!(Path.join(root, "example.txt"), "ABP\n")
  expected = "sha-256:e22NQGKEnrCgPgF93zZGvNy1eqJHta3Ztv3QYqfSomk"
  :ok = AgentBlueprintProtocol.PackageContents.verify(root, :hex, expected)
after
  File.rm_rf!(root)
end
```

## Check artifacts produced by your project

Use Node.js 24 or newer. Run these commands from the export directory. They read the named files and print canonical JSON reports on stdout (without a trailing newline):

```sh
npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 --artifact blueprint.json
npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 --artifact deployment.json
```

Use the filenames saved by the [producer walkthrough](compose-and-sign.md), or substitute your build outputs. A valid report has `format: "agent-blueprint-protocol-artifact-report"`, `verdict: "valid"`, and `kind: "blueprint"` or `"deployment"`. Invalid reports have `verdict: "invalid"` and each decoder's denial code. Treat every nonzero status as failure.

For the Blueprint and Manifest shown here, artifact mode checks canonical
bytes, structure, portability, and digest. Check signatures and compare the
pair in a separate step. A terminal TaskEnvelope takes the receipt path and
requires the receiver's trusted key file. Supply `--keys` with a JSON object
whose `keys` array contains records with `key_id` and `key` (raw Ed25519 public
bytes in unpadded base64url). This differs from the pair script's host config.

A minimal GitHub Actions workflow, for a project that commits the two canonical files, is:

```yaml
name: Check protocol artifacts
on: [push, pull_request]
jobs:
  artifacts:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '24'
      - run: npx --yes @agent-blueprint-protocol/verifier@1.6.0-rc.1 --artifact blueprint.json
      - run: npx --yes @agent-blueprint-protocol/verifier@1.6.0-rc.1 --artifact deployment.json
```

If your project generates artifacts, run its producer build before these checks. An artifact check needs the actual output files.

### Check a pair with host inputs

Install `@agent-blueprint-protocol/verifier@1.6.0-rc.1`. Save this complete script as `verify-pair.mjs`. The third argument is a host-owned JSON configuration file. Public keys and observations must come from the host's trusted inventory; copying the artifact's declarations would only demonstrate equality. Do not put private keys in this file.

```js
import { readFileSync } from "node:fs";
import { decodeBlueprint, decodeDeployment, reconcile } from "@agent-blueprint-protocol/verifier";

const [blueprintPath, deploymentPath, configPath] = process.argv.slice(2);
if (!blueprintPath || !deploymentPath || !configPath) {
  throw new Error("Usage: node verify-pair.mjs <blueprint.json> <deployment.json> <host-inputs.json>");
}
const config = JSON.parse(readFileSync(configPath, "utf8"));
const blueprint = decodeBlueprint(readFileSync(blueprintPath));
const deployment = decodeDeployment(readFileSync(deploymentPath));
if (!blueprint.ok) throw new Error(blueprint.error.code);
if (!deployment.ok) throw new Error(deployment.error.code);
const result = reconcile(blueprint.value, deployment.value, {
  hostBounds: config.hostBounds,
  support: {
    revisions: new Set(config.revisions), coreFields: new Set(config.coreFields),
    registry: config.registry, schemas: config.schemas,
  },
  keys: config.keys.map(key => ({
    keyId: key.keyId, algorithm: "ed25519", key: Buffer.from(key.keyBase64url, "base64url"),
  })),
  protectedClamp: config.protectedClamp,
  observations: config.observations,
  procedure: config.procedure,
});
if (!result.ok) throw new Error(result.error.code);
const evidence = result.value;
const verifiedSignatures = [];
for (const artifact of ["blueprint", "deployment"]) {
  const signature = evidence.checks.find(c => c.surface === "signatures" &&
    c.subject.length === 1 && c.subject[0] === artifact);
  if (signature?.verified === true) verifiedSignatures.push(artifact);
  if (config.requireSignatures && signature?.verified !== true) {
    throw new Error("Required artifact signature remains unverified");
  }
}
const binding = evidence.checks.find(c => c.surface === "bind" &&
  c.subject.length === 1 && c.subject[0] === "deployment");
const detail = binding?.detail;
for (const kind of config.requiredBindingChecks) {
  if (detail === null || typeof detail !== "object" || Array.isArray(detail) ||
      !Array.isArray(detail.checked) || !detail.checked.includes(kind)) {
    throw new Error("Required binding check remains unverified");
  }
}
console.log(JSON.stringify({
  verified_signatures: verifiedSignatures,
  effective_bounds: evidence.effective_bounds, clamps: evidence.clamps,
  not_verified: evidence.not_verified,
}));
```

This example `host-inputs.json` is runnable with the unsigned samples shipped by the [npm package](../tutorials/typescript.md). It deliberately requires no signatures or optional binding observations:

```json
{
  "revisions": [1], "coreFields": [], "registry": {}, "schemas": {}, "keys": [],
  "hostBounds": {
    "max_attempts": 2, "max_concurrency": 2,
    "max_cost": {"amount": 1000, "currency": "USD"},
    "max_depth": 8, "max_descendants": 64, "max_elapsed_ms": 60000,
    "max_fan_out": 4, "max_tokens": 100000,
    "classification_ceiling": {"ordinal": "internal", "markers": []},
    "disclosure_ceiling": "none", "effect_impact_ceiling": "ordinary",
    "authority_trait": "none", "approval_trait": "none"
  },
  "protectedClamp": "acknowledge",
  "observations": {"now": null, "maxAttestationAgeMs": null, "observed": {}},
  "requireSignatures": false,
  "requiredBindingChecks": []
}
```

```sh
node verify-pair.mjs node_modules/@agent-blueprint-protocol/verifier/dist/examples/echo-blueprint.json node_modules/@agent-blueprint-protocol/verifier/dist/examples/echo-deployment.json host-inputs.json
```

For the signed example, copy the exported artifacts into your build inputs.
Keep the host inputs separately. Before editing the example host inputs, run
the same script with the signed pair and `keys: []`. It exits nonzero with
`signature_key_unsupported` even if `requireSignatures` is `false`.

```sh
node verify-pair.mjs blueprint.json deployment.json host-inputs.json
```

The host operator obtains `public-key.json` through an authenticated channel
and confirms it belongs to the intended signer. Add that record to `keys` and
set `requireSignatures` to `true`, then rerun the command. A successful signed
pair lists both `"blueprint"` and `"deployment"` in `verified_signatures`.
The record contains the key ID and unpadded base64url public bytes.

If CI requires descriptor and binding-age checks, supply independent values
in `observations` and list `binding_descriptors` and `binding_staleness` in
`requiredBindingChecks`. For a Manifest with the critical procedure extension,
include its held schema in `schemas` and the host's attempt-scoped
`ProcedureInputs` in `procedure`. See [host integration](host-integration.md)
for the input sources.

## Check a verifier implementation

The corpus contains shared inputs and expected results. A passing run establishes agreement on those cases.

### Elixir

From the repository root, run the Mix alias to build and execute the Elixir conformance runner:

```sh
mix conformance.verify
```

To save the per-case results document, build the escript and run it with the results option:

```sh
mix escript.build
./agent_blueprint_protocol_conformance --results --corpus priv/conformance > results.json
```

The command writes the canonical results document to standard output and a corpus identity line to standard error.

### npm

From the repository root, run the npm CLI against the repository corpus:

```sh
npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 --results --corpus ./priv/conformance > results.json
```

The results document has the format name, corpus and registry digests, and one result row per case. It contains no implementation identity.

## Exit codes

| Command | Exit | Meaning |
|---|---:|---|
| Elixir corpus runner | 0 | All cases agree. |
| Elixir corpus runner | 1 | At least one case disagrees. |
| Elixir corpus runner | 2 | Usage, read, or corpus-integrity failure. |
| npm corpus runner | 0 | Agreement, a valid artifact, help, or version output. |
| npm corpus runner | 1 | Disagreement or invalid artifact. |
| npm corpus runner | 2 | Usage, read, or corpus-integrity failure. |
| npm corpus runner | 3 | Internal invariant failure. |
| External harness | 0 | All results agree. |
| External harness | 2 | Usage, corpus-integrity, or claim-input failure. |
| External harness | 3 | Internal error. |
| External harness | 10 | Handshake mismatch. |
| External harness | 11 | Duplicate response identifier. |
| External harness | 12 | A successful adapter exit omitted a response. |
| External harness | 13 | Extra response. |
| External harness | 14 | Response out of order or an unexpected identifier. |
| External harness | 15 | Malformed response line or response shape. |
| External harness | 16 | Response line exceeded its size limit. |
| External harness | 17 | Response missed its deadline. |
| External harness | 18 | Adapter could not start, exited early, or returned a nonzero status. |
| External harness | 19 | Result disagreed with the expected projection. |

The [runner contract](../../spec/conformance/runner.md) defines result projections and runner statuses. The [execution protocol](../../spec/conformance/execution.md) defines harness responses and exit codes.

### Check another implementation

Copy the corpus to `./conformance` from `node_modules/@agent-blueprint-protocol/verifier/dist/corpus/` or the release asset's `conformance/` directory. Then run the npm harness with the adapter executable after `--`, replacing `./example-adapter` with the implementation's adapter.

```sh
npx @agent-blueprint-protocol/verifier@1.6.0-rc.1 conformance run --corpus ./conformance --results results.json -- ./example-adapter
```

The harness compares the adapter's complete result projections. It writes a results document after a clean run.

For a complete installed-package run against the shipped adapter, including corpus acquisition and every unsigned-claim flag, follow the [terminal exchange walkthrough](conformance.md).

## Next steps

- [Conformance guide](conformance.md)
- [Architecture](../topics/protocol/architecture.md)
- [External execution protocol](../../spec/conformance/execution.md)
