# Federation carrier mapping

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for implementers of A2A and MCP Federation carriers. You will map envelope fields and convert native task states. A carrier is the transport-specific representation of a Federation TaskEnvelope. The normative rules are in [protocol section 11](../../../spec/protocol.md).

The active namespace is `io.github.baselabs/federation`. Producers use the A2A metadata URI and MCP `_meta` key below. The deprecated namespace remains recognized.

| Transport | Active carrier key | Deprecated carrier key |
|---|---|---|
| A2A task metadata | `https://baselabs.github.io/agent_blueprint_protocol/extensions/federation` | `https://example.com/extensions/federation` |
| MCP task `_meta` | `io.github.baselabs/federation` | `com.example/federation` |

## Field placement

| Envelope member | A2A carrier | MCP carrier |
|---|---|---|
| `task_identity` | `Task.id` | `Task.taskId` |
| `idempotency_identity` | Federation extension body | Federation extension body |
| `parent_execution_reference` | Federation extension body | Federation extension body |
| `initiating_subject` | Federation extension body | Federation extension body |
| `blueprint_digest` | Federation extension body | Federation extension body |
| `deployment_digest` | Federation extension body | Federation extension body |
| `input_commitment` | Federation extension body | Federation extension body |
| `result_schema` | Federation extension body | Federation extension body |
| `result_classification_ceiling` | Federation extension body | Federation extension body |
| `time_policy` | Federation extension body | Federation extension body |
| `resource_policy` | Federation extension body | Federation extension body |
| `recovery_handle` | `Task.id` | `Task.taskId` |
| `issuer` | Federation extension body | Federation extension body |
| `subject` | Federation extension body | Federation extension body |
| `audience` | Federation extension body | Federation extension body |
| `identity_mapping_evidence` | Federation extension body | Federation extension body |
| `checkpoint_request` | Federation extension body | Federation extension body |
| `checkpoint_status` | `Task.status.state` | `Task.status` |
| `checkpoint_commitment` | Federation extension body | Federation extension body |
| `terminal_state` | `Task.status.state` | `Task.status` |
| `evidence_receipt` | Federation extension body | Federation extension body |
| `compatibility_reference` | Federation extension body | Federation extension body |
| `authority_proof_references` | Federation extension body | Federation extension body |

## Mapping identity

`AgentBlueprintProtocol.Federation.mapping_identity/0` and the TypeScript
package-root `federationMappingIdentity()` expose the digest of the
compiled mapping data. The digest covers all 23 ordered rows, including
their full location strings and verdicts. Compute it from the mapping
data returned by the implementation if you need an independent check.

A producer can carry the digest in a named `compatibility_reference`
entry. A receiver that pins it checks the signed reference for an exact
match. The [federation guide](federation.md)
describes when verification performs the comparison.

## State codecs

Use the public functions below. A state without a lossless conversion
returns a typed denial.

| Operation | Elixir | npm package root |
|---|---|---|
| Envelope decode / canonical bytes | `Federation.decode/2`, `canonical_bytes/1` | `decodeFederationEnvelope`, `canonicalBytes` |
| Mapping rows | `federation_mapping/0` | `federationMapping()` returning a `Result` |
| Mapping identity | `Federation.mapping_identity/0` | `federationMappingIdentity()` returning a `Result` |
| Carrier codecs | `to_a2a_carrier/1`, `from_a2a_carrier/1`, MCP equivalents | `toA2aCarrier`, `fromA2aCarrier`, `toMcpCarrier`, `fromMcpCarrier` |
| Commitment | `Federation.terminal_commitment/1` | `terminalCommitment` |
| Commitment verification and receiver context | `Federation.verify_commitment/2`, `Federation.Context` | `verifyCommitment`, `FederationContext` |

The shipped conformance corpus covers carrier decoding, state conversion,
terminal commitment verification, and receipt conflicts.

## Next steps

- [Read the Federation guide](federation.md)
- [Run the conformance checks](../../how-to/verifying-in-ci.md)
- [Read the normative Federation profile](../../../spec/protocol.md)
