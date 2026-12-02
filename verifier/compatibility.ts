// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { isValue } from "./value.ts";
// The compatibility surface, the mirror of AgentBlueprintProtocol.Compatibility:
// identity-exact or error. A manifest identity (one build_identities entry)
// is matched only by an observed identity carrying the EXACT
// (kind, name, version, digest) tuple; ranges deny
// compatibility_identity_inexact on BOTH sides; a manifest identity with no
// exact observed counterpart denies compatibility_entry_missing; duplicate
// candidates deny compatibility_duplicate_entry.

import type { Deployment } from "./deployment.ts";
import * as digest from "./digest.ts";
import { keyfind } from "./registry_engine.ts";
import type { Value } from "./value.ts";

// Observed identities are UNTRUSTED input (the runner builds them straight
// from corpus values; a non-string field carries the raw Value).
// validatedObserved re-checks every field through unknown, so these field
// types document the intended shape, not a pre-validated one.
export interface ObservedIdentity {
  kind: string | null | Value;
  name: string | null | Value;
  version: string | null | Value;
  digest: string | null | Value;
}

export interface Observed {
  identities: ObservedIdentity[];
}

export interface Check {surface:"compatibility";subject:(string|number)[];verified:true;detail:string}
type VResult = { ok: true; checks:Check[] } | { ok: false; e: string; subject?: (string|number)[] };

interface Identity {
  kind: string;
  name: string;
  version: string;
  digest: string;
}

const IDENTITY_KEYS = ["kind", "name", "version", "digest"] as const;
const EXACT_CHARSET = /^[A-Za-z0-9.+-]+$/;

export function verify(deployment: Deployment, observed: Observed): VResult {
  if (!deployment || !isValue(deployment.value) || !observed || !Array.isArray(observed.identities)) return { ok: false, e: "invalid_type",subject:["observed"] };
  const manifest = manifestIdentities(deployment);
  if (!manifest.ok) return manifest;
  const validated = validatedObserved(observed.identities);
  if (!validated.ok) return validated;
  return matchManifest(manifest.v, validated.v);
}

// The exactness predicate (public on the twin): total over junk input; any
// non-conforming shape answers false.
export function exact(identity: { version: string | null }): boolean {
  if (!identity || typeof identity !== "object") return false;
  const version = identity.version;
  if (typeof version !== "string") return false;
  const release = version.split("-")[0]!.split("+")[0]!;
  const segments = release.split(".");
  const lowered = version.toLowerCase();

  return (
    version !== "" &&
    EXACT_CHARSET.test(version) &&
    !["*", "latest"].includes(lowered) &&
    !segments.some((s) => ["x", "X", "*"].includes(s))
  );
}

// The manifest side: read build_identities with member indices. Absent
// member, non-array member, empty array, or a malformed entry denies typed.
function manifestIdentities(deployment: Deployment): { ok: true; v: Identity[] } | { ok: false; e: string;subject?: (string|number)[] } {
  if (deployment.value.t !== "obj") return { ok: false, e: "invalid_type",subject:["build_identities"] };
  const found = keyfind(deployment.value.v, "build_identities");
  if (found === null) return { ok: false, e: "missing_required_field",subject:["build_identities"] };
  if (found.t !== "arr") return { ok: false, e: "invalid_type",subject:["build_identities"] };
  if (found.v.length === 0) return { ok: false, e: "invalid_cardinality",subject:["build_identities"] };

  const out: Identity[] = [];
  for (const [index,entry] of found.v.entries()) {
    const identity = identityOf(entry);
    if (identity === null) return { ok: false, e: "invalid_type",subject:["build_identities",index] };
    out.push(identity);
  }
  return { ok: true, v: out };
}

// Exactly the four members, every value a string.
function identityOf(entry: Value): Identity | null {
  if (entry.t !== "obj" || entry.v.length !== 4) return null;
  const identity: Record<string, string> = {};
  for (const key of IDENTITY_KEYS) {
    const found = keyfind(entry.v, key);
    if (found === null || found.t !== "str") return null;
    identity[key] = found.v;
  }
  return identity as unknown as Identity;
}

// The observed side: host-built, so every shape is checked here.
function validatedObserved(identities: ObservedIdentity[]): { ok: true; v: Identity[] } | { ok: false; e: string;subject?: (string|number)[] } {
  const out: Identity[] = [];
  for (const [index,identity] of identities.entries()) {
    const record = identity as unknown as Record<string, unknown>;
    const wellFormed =
      typeof record === "object" &&
      record !== null &&
      Object.keys(record).length === 4 &&
      IDENTITY_KEYS.every((key) => Object.hasOwn(record, key) && typeof record[key] === "string");
    if (!wellFormed) return { ok: false, e: "invalid_type",subject:["identities",index] };
    const shaped = identity as unknown as Identity;
    if (!exact(shaped)) return { ok: false, e: "compatibility_identity_inexact",subject:["identities",index] };
    out.push(shaped);
  }
  return { ok: true, v: out };
}

// Match, manifest member order: per identity, its own exactness, the
// unique-by name re-assertion, then the observed candidates with the exact
// tuple. None denies missing; many deny duplicate; one emits the check with
// the parsed observed digest.
function matchManifest(manifest: Identity[], observed: Identity[]): VResult {
  const seen = new Set<string>();
  const checks:Check[]=[];
  for (const [index,identity] of manifest.entries()) {
    if (!exact(identity)) return { ok: false, e: "compatibility_identity_inexact",subject:["build_identities",index] };
    if (seen.has(identity.name)) return { ok: false, e: "compatibility_duplicate_entry",subject:["build_identities",index] };

    const candidates = observed.filter((o) => matches(identity, o));
    if (candidates.length === 0) return { ok: false, e: "compatibility_entry_missing",subject:["build_identities",index] };
    if (candidates.length > 1) return { ok: false, e: "compatibility_duplicate_entry",subject:["build_identities",index] };

    const parsed = digest.fromTagged(candidates[0]!.digest);
    if (!parsed.ok) return {...parsed,subject:["build_identities",index]};
    checks.push({surface:"compatibility",subject:["build_identities",index],verified:true,detail:digest.toTagged(parsed.v)});
    seen.add(identity.name);
  }
  return { ok: true,checks };
}

function matches(identity: Identity, observed: Identity): boolean {
  return IDENTITY_KEYS.every((key) => identity[key] === observed[key]);
}
