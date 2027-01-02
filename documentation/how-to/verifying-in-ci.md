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
bytes in unpadded base64url). Use the pair check for Blueprint and Deployment signatures.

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

Run the same strict import as your host against the producer's canonical
files. Install the package with the [TypeScript tutorial](../tutorials/typescript.md).
Save this entry point as `verify-pair.mjs`. Its third argument is the
path to a trusted ES module whose default export is an async function
returning the host's `ImportInputs`. Use the complete worked example
to construct the inputs from your own trust store and environment.

```sh
node verify-pair.mjs blueprint.json deployment.json host-inputs.mjs
```

```js
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import {
  decodeCheckedBlueprint, decodeCheckedDeployment, importEvidence, importScope, strictImport,
} from "@agent-blueprint-protocol/verifier";

const [blueprintPath, deploymentPath, inputsPath] = process.argv.slice(2);
if (!blueprintPath || !deploymentPath || !inputsPath) {
  throw new Error("Usage: node verify-pair.mjs <blueprint> <deployment> <host-inputs.mjs>");
}
const { default: readHostInputs } = await import(pathToFileURL(resolve(inputsPath)).href);
const inputs = await readHostInputs();
const blueprint = decodeCheckedBlueprint(readFileSync(blueprintPath));
const deployment = decodeCheckedDeployment(readFileSync(deploymentPath));
if (!blueprint.ok) throw new Error(JSON.stringify(blueprint.error));
if (!deployment.ok) throw new Error(JSON.stringify(deployment.error));

const checked = strictImport(blueprint.value, deployment.value, inputs);
if (!checked.ok) throw new Error(JSON.stringify(checked.error));
const scope = importScope(checked.value);
if (!scope.ok) throw new Error(JSON.stringify(scope.error));
const evidence = importEvidence(checked.value, scope.value);
if (!evidence.ok) throw new Error(JSON.stringify(evidence.error));
console.log(JSON.stringify({ scope: scope.value, acknowledgments: evidence.value.acknowledgments }));
```

In Elixir, use `Blueprint.decode_checked/2`, `Deployment.decode_checked/2`
and `Reconcile.strict_import/3` with the same policy and observations.

Pin each signer under the expected artifact purpose and scope. Provision
keys and the release rule through a trusted channel. Collect timestamped
lifecycle, installed builds, and descriptor and schema observations from
the environment under check. Where Procedure is critical, include the
held schema in Deployment support and the independent expected attempt,
boundary and phase in the inventory inputs.

If a required observation is absent, the command exits nonzero. To permit
an omission, configure exactly that check in policy and supply its
matching acknowledgment. See [host integration](host-integration.md) for
the inventory and [reading evidence](reading-evidence.md) for the scope
and output.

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
