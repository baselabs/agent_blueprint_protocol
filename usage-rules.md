# Agent Blueprint Protocol usage rules

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Follow these rules when writing Elixir or TypeScript code that consumes
Agent Blueprint Protocol. See [compatibility](documentation/topics/releases/stability.md)
for supported environments and the [glossary](documentation/topics/protocol/glossary.md)
for protocol terms.

## Decode received snapshots

Keep the original canonical bytes. Use a checked decode when receiving an
artifact, and a draft when authoring it.

- Correct: `{:ok, blueprint} = AgentBlueprintProtocol.Blueprint.decode_checked(bytes)`
- Incorrect: decode then re-encode incoming bytes and treat that as received-byte equality.

## Keep authorization in the host

Authorization stays separate. Apply the host's current policy to evidence.

- Correct: require matching scope and the specific facts the host needs.
- Incorrect: treat `result.ok` as permission to execute.

## Match typed denials

Match `%AgentBlueprintProtocol.Error{}` on failure. In TypeScript, check `ok`
before reading the value. Switch exhaustively on `ErrorCode`, as shown in the
[TypeScript tutorial](documentation/tutorials/typescript.md).

- Correct: `{:error, %AgentBlueprintProtocol.Error{code: code}} = result`
- Incorrect: `{:error, code} = result` when `code` is expected to be an atom.

## Strictly import and retain scope

Set policy independently of the artifacts. Supply current lifecycle and
observations at import. Retain the resulting scope in host-owned state and
use it to open evidence or check a call. See
[host integration](documentation/how-to/host-integration.md).

- Correct: `Reconcile.evidence(checked, retained_scope)`.
- Incorrect: build an evidence map, or accept a saved scope from the same untrusted source as the result.

## Pin each signer separately

Supply public keys from the host's trusted inventory. Pin purpose, scope
and the required fingerprints for each artifact. Use the
[producer guide](documentation/how-to/compose-and-sign.md) for signing.

- Correct: set separate `blueprint_signers` and `deployment_signers` requirements.
- Incorrect: trust a key supplied by the artifact it would verify.

## Check the same call twice

Use current host inputs before sending and on return. Retain the pre-send
commitment separately and compare it before using the returned value.

- Correct: pass the saved commitment with the original arguments and returned bytes.
- Incorrect: accept a commitment supplied by the caller or recompute it from changed arguments.

## Import TypeScript from the package root

Use the package's declared exports.

- Correct: `import { decodeCheckedBlueprint } from "@agent-blueprint-protocol/verifier"`
- Incorrect: `import { decode } from "@agent-blueprint-protocol/verifier/dist/verifier/blueprint.js"`
