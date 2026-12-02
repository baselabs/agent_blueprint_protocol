// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

// The protocol-owned registry and schemas. Hosts supply other
// registrations through negotiation support. The corpus binds both runtimes
// to the same registry content digest.

import * as digest from "./digest.ts";
import { encode } from "./canonical.ts";
import type { Value } from "./value.ts";
import { bool, int, nil, obj, str } from "./value.ts";
import { tagged } from "./plain.ts";
import { PROCEDURE_SCHEMA } from "./procedure_schema.ts";

export type Criticality = "critical" | "optional";
export type RegState = "reserved" | "active" | "deprecated" | "retired";

export interface RegistryEntry {
  namespace: string;
  owner: string;
  criticality: Criticality;
  state: RegState;
  schema_digest: string | null; // tagged digest string, null until authored
  a2a_uri: string;
  promoted_at_revision: number | null;
}

// The federation envelope's minimal schema, owned by this package, inside
// the bounded dialect (closed object, no reserved-semantics names).
export function federationSchema(): Value {
  return obj([
    ["additionalProperties", bool(false)],
    [
      "properties",
      obj([
        ["issuer", obj([["type", str("string")]])],
        ["subject", obj([["type", str("string")]])],
        ["audience", obj([["type", str("string")]])],
      ]),
    ],
    ["type", str("object")],
  ]);
}

function taggedSchemaDigest(schema: Value): string {
  const jcs = encode(schema);
  if (!jcs.ok) throw new Error("registered schema must encode");
  return digest.toTagged(digest.hash("extension_schema", Buffer.from(jcs.v, "utf8")));
}

function entries(): RegistryEntry[] {
  return [
    {
      namespace: "com.example/federation",
      owner: "Agent Blueprint Protocol",
      criticality: "critical",
      state: "deprecated",
      schema_digest: taggedSchemaDigest(federationSchema()),
      a2a_uri: "https://example.com/extensions/federation",
      promoted_at_revision: null,
    },
    {
      namespace: "io.github.baselabs/federation",
      owner: "Agent Blueprint Protocol",
      criticality: "critical",
      state: "active",
      schema_digest: taggedSchemaDigest(federationSchema()),
      a2a_uri: "https://baselabs.github.io/agent_blueprint_protocol/extensions/federation",
      promoted_at_revision: null,
    },
    {
      namespace: "io.github.baselabs/procedure",
      owner: "Agent Blueprint Protocol",
      criticality: "critical",
      state: "active",
      schema_digest: taggedSchemaDigest(tagged(PROCEDURE_SCHEMA)),
      a2a_uri: "https://baselabs.github.io/agent_blueprint_protocol/extensions/procedure",
      promoted_at_revision: null,
    },
  ];
}

export function registeredExtensions(): RegistryEntry[] {
  return entries();
}

export function entry(namespace: string): RegistryEntry | null {
  return entries().find((candidate) => candidate.namespace === namespace) ?? null;
}

// The registry content digest (the corpus-registry binding): hash over the
// JCS of entries projected to their declared field set, keyed by namespace.
export function registryDigest(): string {
  const projected = obj(
    entries().map((entry) => [
      entry.namespace,
      obj([
        ["a2a_uri", str(entry.a2a_uri)],
        ["criticality", str(entry.criticality)],
        ["owner", str(entry.owner)],
        [
          "promoted_at_revision",
          entry.promoted_at_revision === null ? nil : int(entry.promoted_at_revision),
        ],
        ["schema_digest", entry.schema_digest === null ? nil : str(entry.schema_digest)],
        ["state", str(entry.state)],
      ]),
    ]),
  );
  const jcs = encode(projected);
  if (!jcs.ok) throw new Error("registry projection must encode");
  return digest.toTagged(digest.hash("extension_registry", Buffer.from(jcs.v, "utf8")));
}
