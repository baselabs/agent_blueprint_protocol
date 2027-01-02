# Extensions

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for producers and consumers that exchange namespaced extension data. You will learn how negotiation handles registry states and how to look up or register a namespace.

An extension is a namespaced value in an artifact's `extensions` member. A registry entry records its criticality and lifecycle state.

## Negotiation outcomes

| Registry state | Critical payload | Optional payload |
|---|---|---|
| Active, matching criticality | Schema and semantic check required. | Checked with held schema and semantic support; otherwise retained. |
| Deprecated, matching criticality | Same checks, with `extension_deprecated`. | Same dispositions, with `extension_deprecated`. |
| Active or deprecated, differing criticality | `extension_criticality_conflict`. | `extension_criticality_conflict`. |
| Retired | `extension_retired`. | Retained with `extension_retired`. |
| Reserved | `extension_unknown_critical`. | Retained with `extension_unknown_optional_retained`. |
| Unregistered | `extension_unknown_critical`. | Quarantined with `extension_unknown_optional_retained`. |

A strict extension fact names its artifact side, namespace, lifecycle and
disposition. It also carries the schema digest and semantic rule identity
when compared. A required optional extension must be present and checked.
For a retained or quarantined optional payload, strict import requires an
exact [omission acknowledgment](../../how-to/host-integration.md).

## Read the registry

Use `registered_extensions/0` to inspect registry entries. Match a namespace and use the returned fields you need:

From `iex -S mix` in any project with the dependency installed, run:

```elixir
entry = Enum.find(AgentBlueprintProtocol.ExtensionRegistry.registered_extensions(), &(&1.namespace == "io.github.baselabs/federation"))
state = case entry && {entry.criticality, entry.state} do {:critical, :active} -> :supported; {:critical, :deprecated} -> :deprecated; _unknown -> :unknown end
state # => :supported
```

Registry entries may gain fields or lifecycle names. When reading a state value, match known names and keep a catch-all branch.

## MCP `_meta` keys

An extension carried in MCP `_meta` uses its namespace as the metadata key. For registry registration, the namespace must have at least two lowercase prefix labels before the slash. Each label starts with a lowercase letter, ends with a lowercase letter or digit, and contains only lowercase letters, digits, or hyphens.

The name after the slash is nonempty. It starts and ends with a lowercase letter or digit. Its interior may also contain lowercase letters, digits, hyphens, underscores, and dots. These lowercase and two-label rules are stricter than the MCP key grammar. Prefixes whose second label is `mcp` or `modelcontextprotocol` are reserved.

## Register a namespace with the host

The registry ships the active `io.github.baselabs/federation` registration
and the deprecated `com.example/federation` spelling. Both are critical
and pin the federation schema. The deprecated spelling remains supported
throughout 1.x. The active, critical `io.github.baselabs/procedure` registration
pins the [procedure identity schema and binding rules](procedure-identity.md)
for Deployment Manifests.

Supply product and third-party entries in the host's per-side
`Negotiation.StrictSupport.extensions` or `StrictSupport.extensions`.
Each rule combines a registration, the held schema and a predicate that
tests content under `body`. For a compiled namespace, keep its criticality
and schema pin. The [Procedure extension](procedure-identity.md) uses its own
semantic check and the host's expected attempt context. A predicate you supply
for it is evaluated as well, and both must pass.

This Elixir example checks a hypothetical registration whose schema requires
a string and whose host accepts the value `"one"`. The producer prepares its
canonical Blueprint with the extended body. The host declares its rule
separately.

```elixir
alias AgentBlueprintProtocol.{Blueprint, Canonicalization, Digest, Error, ExtensionRegistry, Json, Negotiation}

namespace = "com.example.vendor/record"
{:ok, schema} =
  Json.decode(~s({"additionalProperties":false,"properties":{"value":{"type":"string"}},"required":["value"],"type":"object"}))
{:ok, schema_bytes} = Canonicalization.encode(schema)
pin = Digest.to_tagged(Digest.hash(:extension_schema, schema_bytes))

registration = %ExtensionRegistry{
  namespace: namespace, owner: "ExampleVendor", criticality: :critical,
  state: :active, schema_digest: pin, a2a_uri: "https://example.com/extensions/record",
  promoted_at_revision: nil
}
{:ok, predicate} = Json.decode(~s({"op":"eq","path":["body","value"],"value":"one"}))
rule = %Negotiation.ExtensionRule{registration: registration, schema: schema, predicate: predicate}

example = Application.app_dir(:agent_blueprint_protocol, "priv/examples/echo-blueprint.json")
{:ok, {:object, members}} = Json.decode(File.read!(example))
put = fn fields, key, value -> List.keystore(fields, key, 0, {key, value}) end
body = {:object, [{"value", {:string, "one"}}]}
regions = {:object, [{"critical", {:object, [{namespace, body}]}}, {"optional", {:object, []}}]}
members = put.(members, "extensions", regions)
{:ok, draft} = Blueprint.from_value({:object, members})
digest = draft |> Blueprint.content_digest() |> Digest.to_tagged()
{:ok, bytes} = Canonicalization.encode({:object, put.(members, "content_digest", {:string, digest})})
{:ok, checked} = Blueprint.decode_checked(bytes)

{:ok, core_fields} = Blueprint.members(1)
support = %Negotiation.StrictSupport{
  revisions: [1], core_fields: core_fields, required_core_fields: [],
  required_extensions: [namespace], extensions: %{namespace => rule}
}

{:ok, %{side: :blueprint, extensions: [%{namespace: ^namespace, lifecycle: :active, disposition: :checked}]}} =
  Negotiation.negotiate_checked(checked, support, nil)

{:error, %Error{code: :extension_unknown_critical}} =
  Negotiation.negotiate_checked(checked, %{support | extensions: %{}}, nil)
```

In TypeScript, use the same registration and predicate in a
`StrictSupport` record. This excerpt assumes `checkedBlueprint` contains
the producer's finished canonical bytes, decoded by `decodeCheckedBlueprint`.

<!-- fragment -->
```ts
import { blueprintMembers, negotiateChecked, type StrictSupport } from "@agent-blueprint-protocol/verifier";

const namespace = "com.example.vendor/record";
const coreFields = blueprintMembers(1);
if (!coreFields.ok) throw new Error(coreFields.error.code);
const support: StrictSupport = {
  revisions: [1], coreFields: coreFields.value, requiredCoreFields: [],
  requiredExtensions: [namespace], eligibility: {},
  extensions: { [namespace]: {
    registration: {
      namespace, owner: "ExampleVendor", criticality: "critical", state: "active",
      schemaDigest: "sha-256:WkeuAuJF6Sw3MWlcvPoV7JLBSPoipNSCFMOk8jCHJYo",
      a2aUri: "https://example.com/extensions/record", promotedAtRevision: null,
    },
    schema: { additionalProperties: false, properties: { value: { type: "string" } },
      required: ["value"], type: "object" },
    predicate: { op: "eq", path: ["body", "value"], value: "one" },
  } },
};
const outcome = negotiateChecked(checkedBlueprint, support);
if (!outcome.ok) throw new Error(outcome.error.code);
```

Use this support with strict import. The
[registry operations guide](../../../spec/registry/OPERATIONS.md) describes
registration syntax and the shipped registry.

## Next steps

- [Read the extension registry rules](../../../spec/protocol.md)
- [Read the error reference](../reference/errors.md)
- [Explore the extension example](../../tutorials/examples.md)
