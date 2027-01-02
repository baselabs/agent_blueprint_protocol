// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

// RFC 8785 JCS encoder, the mirror of AgentBlueprintProtocol.Canonicalization.
//
// The ES6 number oracle lives HERE and only here: canonical
// number emission and the decoder's window admission share one decision, the
// same single-serializer rule the Elixir side enforces by having Json consume
// Canonicalization.number/1. Digits delegate to JSON.stringify (ECMA-262
// §7.1.12.1 IS the native behavior); structure, sorting, and escaping are
// hand-rolled so the corpus exercises this implementation, not V8's wholesale.
//
// Member sort: plain JS string comparison; `<` on strings is UTF-16 code-unit
// lexicographic, exactly RFC 8785 §3.2.3 (U+10000 sorts before U+FF3A).
//
// The decode ↔ canonical import cycle (verify needs decode; decode's window
// rule needs the number oracle) is a node-ESM circular import over hoisted
// function declarations, resolved at call time, never at module init.

import type { Bounds } from "./bounds.ts";
import { coerce, maximum } from "./bounds.ts";
import { decode } from "./decode.ts";
import type { Value } from "./value.ts";
import { err, ok, IJSON_MAX } from "./value.ts";

const SHORT_ESCAPES: Record<number, string> = {
  0x08: "b",
  0x09: "t",
  0x0a: "n",
  0x0c: "f",
  0x0d: "r",
};

export function encode(
  value: unknown,
  bounds?: Bounds | Record<string, unknown>,
): { ok: true; v: string } | { ok: false; e: string } {
  const normalized = coerce(bounds === undefined ? maximum() : bounds);
  if (!normalized.ok) return normalized;
  const profile = normalized.v;
  const out: Output = { parts: [], remaining: profile.bytes };
  const walked = walk(value as Value, out, profile, 0, { nodes: 0 });
  return walked.ok ? ok(out.parts.join("")) : walked;
}

export function verify(
  input: Buffer | string,
  bounds?: Bounds,
): { ok: true; v: Value } | { ok: false; e: string } {
  const decoded = decode(input, bounds);
  if (!decoded.ok) return decoded;
  const reEncoded = encode(decoded.v, bounds);
  if (!reEncoded.ok) return reEncoded;
  const original = typeof input === "string" ? input : input.toString("utf8");
  if (reEncoded.v === original) return ok(decoded.v);
  return err("non_canonical_bytes");
}

// ---- the ES6 number oracle ------------------------------------------------------

export function number(f: number): string {
  if (!Number.isFinite(f)) throw new Error("canonical.number: non-finite float");
  if (f === 0) return "0";
  if (f < 0) return "-" + number(-f);
  return JSON.stringify(f);
}

// ---- encode walk ----------------------------------------------------------------

interface Output {
  parts: string[];
  remaining: number;
}

function spend(out: Output, bytes: number): boolean {
  if (bytes > out.remaining) return false;
  out.remaining -= bytes;
  return true;
}

function emit(out: Output, token: string) {
  if (!spend(out, token.length)) return err("ceiling:bytes");
  out.parts.push(token);
  return ok(undefined);
}

function walk(value: Value, out: Output, bounds: Bounds, depth: number, counter: { nodes: number }): { ok: true } | { ok: false; e: string } {
  if (value === null || typeof value !== "object") return err("invalid_type");
  if (++counter.nodes > bounds.nodes) return err("ceiling:nodes");
  if (value.t === "arr" || value.t === "obj") {
    if (!Array.isArray(value.v)) return err("invalid_type");
    if (depth >= bounds.depth) return err("ceiling:depth");
    const field = value.t === "arr" ? "items" : "members";
    if (value.v.length > bounds[field]) return err(`ceiling:${field}`);
  }
  switch (value.t) {
    case "null":
      return emit(out, "null");
    case "bool":
      if (typeof value.v !== "boolean") return err("invalid_type");
      return emit(out, value.v ? "true" : "false");
    case "int":
      if (!Number.isSafeInteger(value.v) || Math.abs(value.v) > IJSON_MAX) {
        return err("integer_magnitude");
      }
      return emitNumber(String(value.v), out, bounds.number_lexeme);
    case "float":
      if (typeof value.v !== "number") return err("invalid_type");
      if (!Number.isFinite(value.v)) return err("invalid_number");
      return emitNumber(number(value.v), out, bounds.number_lexeme);
    case "str": {
      if (typeof value.v !== "string") return err("invalid_type");
      const bytes = Buffer.byteLength(value.v);
      if (bytes > bounds.bytes) return err("ceiling:bytes");
      if (bytes > bounds.string) return err("ceiling:string");
      return emitString(out, value.v, bytes, '"');
    }
    case "arr": {
      if (!spend(out, 2 + Math.max(value.v.length - 1, 0))) return err("ceiling:bytes");
      out.parts.push("[");
      for (let i = 0; i < value.v.length; i++) {
        if (i > 0) out.parts.push(",");
        const element = walk(value.v[i]!, out, bounds, depth + 1, counter);
        if (!element.ok) return element;
      }
      out.parts.push("]");
      return ok(undefined);
    }
    case "obj": {
      for (const pair of value.v) {
        if (!Array.isArray(pair) || pair.length !== 2 || typeof pair[0] !== "string") return err("invalid_type");
        const name = pair[0];
        if (Buffer.byteLength(name) > bounds.key) return err("ceiling:key");
        if (!validString(name)) return err("invalid_encoding");
      }
      const sorted = [...value.v].sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
      for (let i = 1; i < sorted.length; i++) {
        if (sorted[i - 1]![0] === sorted[i]![0]) return err("duplicate_member");
      }
      if (!spend(out, 2 + sorted.length + Math.max(sorted.length - 1, 0))) return err("ceiling:bytes");
      out.parts.push("{");
      for (let i = 0; i < sorted.length; i++) {
        if (i > 0) out.parts.push(",");
        const [name, value] = sorted[i]!;
        const key = emitString(out, name, Buffer.byteLength(name), '":');
        if (!key.ok) return key;
        const member = walk(value, out, bounds, depth + 1, counter);
        if (!member.ok) return member;
      }
      out.parts.push("}");
      return ok(undefined);
    }
    default: return err("invalid_type");
  }
}

function emitNumber(token: string, out: Output, limit: number) {
  if (token.length > limit) return err("ceiling:number_lexeme");
  return emit(out, token);
}

function emitString(out: Output, text: string, bytes: number, suffix: '"' | '":') {
  if (!validString(text)) return err("invalid_encoding");
  if (!spend(out, bytes + 2)) return err("ceiling:bytes");
  out.parts.push('"');

  // Raw spans already count toward the UTF-8 total. Charge only the
  // expansion of each escape before adding it.
  let start = 0;
  for (const match of text.matchAll(/["\\\u0000-\u001f]/g)) {
    const replacement = escapeByte(match[0].charCodeAt(0));
    if (!spend(out, replacement.length - 1)) return err("ceiling:bytes");
    if (match.index > start) out.parts.push(text.slice(start, match.index));
    out.parts.push(replacement);
    start = match.index + 1;
  }
  out.parts.push(text.slice(start), suffix);
  return ok(undefined);
}

function escapeByte(code: number): string {
  if (code === 0x22) return '\\"';
  if (code === 0x5c) return "\\\\";
  const short = SHORT_ESCAPES[code];
  return short === undefined ? "\\u" + code.toString(16).padStart(4, "0") : "\\" + short;
}

// Valid for canonical emission: no lone surrogates. JS strings built by the
// scanner are already UTF-8-validated; this is the fail-closed guard for
// directly-constructed values (the Elixir twin's String.valid? check).
function validString(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff) {
      const next = s.charCodeAt(i + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return false;
      i++;
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      return false;
    }
  }
  return true;
}
