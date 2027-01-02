# Agent Blueprint Protocol usage rules

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Follow these rules when writing Elixir or TypeScript code that consumes
Agent Blueprint Protocol. See [compatibility](documentation/topics/releases/stability.md)
for supported environments and the [glossary](documentation/topics/protocol/glossary.md)
for protocol terms.

## Decode before use

Pass decoded values to reconciliation. Keep the original canonical bytes when
comparing digests.

- Correct: `{:ok, blueprint} = AgentBlueprintProtocol.decode_blueprint(bytes)`
- Incorrect: `AgentBlueprintProtocol.reconcile(bytes, deployment, inputs)`

## Keep authorization in the host

Use verification results as evidence for a separate host decision.

- Correct: read `evidence.not_verified` and apply the host's policy.
- Incorrect: treat `{:ok, evidence}` or `result.ok` as permission to execute.

## Match typed denials

Match `%AgentBlueprintProtocol.Error{}` on failure. In TypeScript, check `ok`
before reading the value. Switch exhaustively on `ErrorCode`, as shown in the
[TypeScript tutorial](documentation/tutorials/typescript.md#read-a-denial).

- Correct: `{:error, %AgentBlueprintProtocol.Error{code: code}} = result`
- Incorrect: `{:error, code} = result` when `code` is expected to be an atom.

## Reconcile a Blueprint and Deployment

Pass an `AgentBlueprintProtocol.Reconcile.Inputs` struct with host bounds,
support, and public keys. Read verified checks and `not_verified` with the
[host integration guide](documentation/how-to/host-integration.md).

- Correct: `{:ok, evidence} = AgentBlueprintProtocol.reconcile(blueprint, deployment, inputs)`
- Incorrect: use `AgentBlueprintProtocol.decode_blueprint(bytes)` as the complete import check.

## Verify against host public keys

Supply public keys from the host's trusted inventory. Set `"alg"` to
`"Ed25519"` when producing a new signature. See the
[compose and sign guide](documentation/how-to/compose-and-sign.md) for the signed attributes in stage 3. Compare the verified purpose and content digest as documented by `AgentBlueprintProtocol.Signature.verify/2`.

- Correct: pass the host's configured public keys.
- Incorrect: pass a key supplied by the artifact it would verify.

## Import TypeScript from the package root

Use the package's declared exports.

- Correct: `import { decodeBlueprint } from "@agent-blueprint-protocol/verifier"`
- Incorrect: `import { decode } from "@agent-blueprint-protocol/verifier/dist/verifier/blueprint.js"`
