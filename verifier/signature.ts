// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { parseTimestamp } from "./timestamp.ts";
// Detached JWS verification, the mirror of AgentBlueprintProtocol.Signature:
// RFC 7515 compact + RFC 7797 b64=false unencoded detached payload, Ed25519
// via node:crypto (one-shot verify arg order on node ≥ 24 is
// (algorithm, data, key, signature); probed on v25.9.0), and the
// small-order / off-curve public-key rejection the Elixir twin also
// carries, added after a live finding (:crypto accepts forgeries under small-order keys: under the
// identity key, R = identity with S = 0 verifies for every message; measured
// October 14, 2026, node:crypto on Node 22.23.1 accepts the same forgery and
// Node 24.19.0 rejects it; runtime-dependent, which is why the rule lives
// here), and the strict
// signature rule (R canonical and not small-order, S < L) checked before
// node:crypto, so the verdict never depends on the runtime's backend.
//
// Attestations (verify_attestation) are not mirrored: no corpus surface
// dispatches them and the kind registry is empty by design.

import { createPublicKey, verify as cryptoVerify, type KeyObject } from "node:crypto";
import * as b64 from "./b64url.ts";
import { encode } from "./canonical.ts";
import * as digest from "./digest.ts";
import type { Value } from "./value.ts";
import { member, memberString } from "./corpus.ts";

const HEADER_ALGORITHMS = new Set(["EdDSA", "Ed25519"]);
const PURPOSES = new Set(["blueprint", "deployment", "federation-envelope"]);

export interface PublicKey {
  keyId: string;
  key: Uint8Array; // raw 32-byte Ed25519 encoding
}

export interface Attributes {
  algorithm: "Ed25519";
  contentDigest: digest.Digest;
  createdAt: string;
  keyId: string;
  purpose: "blueprint" | "deployment" | "federation-envelope";
}

type Failure = { ok: false; e: string; subject?: (string|number)[] };
type VerifyResult = { ok: true; v: Attributes } | Failure;

function malformed(subject: string[] = []): Failure {
  return { ok: false, e: "signature_malformed", subject };
}

export function verify(entry: Value, keys: PublicKey[]): VerifyResult {
  if (!Array.isArray(keys) || keys.some((key) => key === null || typeof key !== "object")) return { ok: false, e: "invalid_type" };
  const parts = parseParts(entry);
  if (!parts.ok) return parts;
  const input = parts.v.headerB64 + "." + parts.v.payload;
  const result = check(input, parts.v.signature, parts.v.keyId, keys);
  return result.ok ? { ok: true, v: parts.v.attributes } : result;
}

export function fingerprint(key: PublicKey): string;
export function fingerprint(key: unknown): string | Failure;
export function fingerprint(input: unknown): string | Failure {
  const key = input as PublicKey | null | undefined;
  if (!(key?.key instanceof Uint8Array)) return { ok: false, e: 'invalid_type' };
  return digest.toTagged(digest.hash('signer_fingerprint',
    Buffer.concat([Buffer.from('Ed25519\0'), Buffer.from(key.key)])));
}

export function verifyForArtifact(
  entry: Value,
  purpose: 'blueprint' | 'deployment',
  contentDigest: string,
  keys: PublicKey[],
): {ok: true; v: {attributes: Attributes; fingerprint: string}} | Failure {
  const result = parseParts(entry);
  if (!result.ok) return result;
  const parts = result.v;
  if (parts.attributes.purpose !== purpose) return {ok: false, e: 'signature_not_verified'};
  if (digest.toTagged(parts.attributes.contentDigest) !== contentDigest) {
    return {ok: false, e: 'digest_mismatch'};
  }

  const candidates = keys.filter(key => key.keyId === parts.keyId);
  if (candidates.length === 0) return {ok: false, e: 'signature_key_unsupported'};
  const usable = candidates.filter(key => usableEd25519Key(key.key));
  if (usable.length === 0) return {ok: false, e: 'signature_algorithm_unsupported'};
  if (!strictSignature(parts.signature)) return {ok: false, e: 'signature_not_verified'};

  const input = Buffer.from(parts.headerB64 + "." + parts.payload, "utf8");
  const matches = new Set(usable.filter(key => verifies(input, key, parts.signature)).map(key => fingerprint(key)));
  if (matches.size !== 1) return {ok: false, e: 'signature_not_verified'};
  return {ok: true, v: {attributes: parts.attributes, fingerprint: [...matches][0]!}};
}

export function attributes(entry: Value): VerifyResult {
  const parts = parseParts(entry);
  return parts.ok ? { ok: true, v: parts.v.attributes } : parts;
}

export function signingInput(entry: Value): { ok: true; v: string } | Failure {
  const parts = parseParts(entry);
  if (!parts.ok) return parts;
  return { ok: true, v: parts.v.headerB64 + "." + parts.v.payload };
}

// RFC 7515 detached compact: BASE64URL(JCS(protected)) .. BASE64URL(sig),
// empty payload segment (Appendix F).
export function toCompact(entry: Value): { ok: true; v: string } | Failure {
  const parts = parseParts(entry);
  if (!parts.ok) return parts;
  return { ok: true, v: parts.v.headerB64 + "." + "." + b64.encode(parts.v.signature) };
}

interface Parts {
  attributes: Attributes;
  headerB64: string;
  payload: string;
  signature: Buffer;
  keyId: string;
}

function parseParts(entry: Value): { ok: true; v: Parts } | Failure {
  const shaped = encode(entry);
  if (!shaped.ok) return shaped.e === "invalid_type" ? shaped : malformed();
  if (entry.t !== "obj") return malformed();
  const names = entry.v.map(([k]) => k).sort();
  if (
    names.length !== 3 ||
    names[0] !== "protected" ||
    names[1] !== "signature" ||
    names[2] !== "signed_attributes"
  ) {
    return malformed();
  }

  const header = member(entry, "protected")!;
  const attrs = member(entry, "signed_attributes")!;

  // Header: exactly {alg, b64, crit, kid}; alg is EdDSA or Ed25519 (the twin's
  // algorithm-unsupported denial in the header), b64 exactly false, crit
  // exactly ["b64"], kid a non-empty string.
  if (header.t !== "obj") return malformed(["protected"]);
  const headerNames = header.v.map(([k]) => k).sort();
  if (headerNames.length !== 4 || headerNames.join() !== "alg,b64,crit,kid") {
    return malformed(["protected"]);
  }
  const alg = member(header, "alg");
  if (alg !== null && alg.t === "str" && !HEADER_ALGORITHMS.has(alg.v)) {
    return { ok: false, e: "signature_algorithm_unsupported", subject: ["protected"] };
  }
  if (alg === null || alg.t !== "str") return malformed(["protected"]);
  const b64Flag = member(header, "b64");
  if (b64Flag === null || b64Flag.t !== "bool" || b64Flag.v !== false) return malformed(["protected"]);
  const crit = member(header, "crit");
  if (
    crit === null ||
    crit.t !== "arr" ||
    crit.v.length !== 1 ||
    crit.v[0]!.t !== "str" ||
    crit.v[0]!.v !== "b64"
  ) {
    return malformed(["protected"]);
  }
  const kid = member(header, "kid");
  if (kid === null || kid.t !== "str" || kid.v === "") return malformed(["protected"]);

  // Attributes: exactly the five closed members.
  if (attrs.t !== "obj") return malformed(["signed_attributes"]);
  const attrNames = attrs.v.map(([k]) => k).sort();
  if (
    attrNames.length !== 5 ||
    attrNames.join() !== "algorithm,content_digest,created_at,key_id,purpose"
  ) {
    return malformed(["signed_attributes"]);
  }
  const algorithm = member(attrs, "algorithm");
  if (algorithm !== null && algorithm.t === "str" && algorithm.v !== "Ed25519") {
    return { ok: false, e: "signature_algorithm_unsupported", subject: ["signed_attributes"] };
  }
  if (algorithm === null || algorithm.t !== "str") return malformed(["signed_attributes"]);

  const contentDigest = memberString(attrs, "content_digest");
  if (contentDigest === null) return malformed(["signed_attributes"]);
  const parsedDigest = digest.fromTagged(contentDigest);
  if (!parsedDigest.ok) return malformed(["signed_attributes"]);

  const createdAt = memberString(attrs, "created_at");
  if (createdAt === null || parseTimestamp(createdAt) === null) {
    return malformed(["signed_attributes"]);
  }

  const keyId = memberString(attrs, "key_id");
  if (keyId === null || keyId === "") return malformed(["signed_attributes"]);

  const purpose = memberString(attrs, "purpose");
  if (purpose === null || !PURPOSES.has(purpose)) return malformed(["signed_attributes"]);

  if (kid.v !== keyId) return malformed();

  const signatureBody = member(entry, "signature");
  if (signatureBody === null || signatureBody.t !== "str") return malformed(["signature"]);
  const decodedSignature = b64.decodeStrict(signatureBody.v);
  if (!decodedSignature.ok || decodedSignature.v.length !== 64) return malformed(["signature"]);

  const headerJson = encode(header);
  const attrsJson = encode(attrs);
  if (!headerJson.ok || !attrsJson.ok) return malformed();

  return {
    ok: true,
    v: {
      headerB64: b64.encode(Buffer.from(headerJson.v, "utf8")),
      payload: attrsJson.v,
      signature: decodedSignature.v,
      keyId,
      attributes: {
        algorithm: "Ed25519",
        contentDigest: parsedDigest.v,
        createdAt,
        keyId,
        purpose: purpose as Attributes["purpose"],
      },
    },
  };
}

function check(
  input: string,
  signature: Buffer,
  keyId: string,
  keys: PublicKey[],
): { ok: true } | Failure {
  const candidates = keys.filter((key) => key.keyId === keyId);
  if (candidates.length === 0) return { ok: false, e: "signature_key_unsupported" };

  // usableEd25519Key owns the 32-byte length rule (a second length test
  // here would be redundant and could be deleted with no verdict moving).
  const usable = candidates.filter((key) => usableEd25519Key(key.key));
  if (usable.length === 0) return { ok: false, e: "signature_algorithm_unsupported" };

  if (!strictSignature(signature)) return { ok: false, e: "signature_not_verified" };

  const inputBytes = Buffer.from(input, "utf8");
  for (const key of usable) {
    if (verifies(inputBytes, key, signature)) {
      return { ok: true };
    }
  }
  return { ok: false, e: "signature_not_verified" };
}

function verifies(input: Buffer, key: PublicKey, signature: Buffer): boolean {
  return cryptoVerify(null, input, keyObject(key.key), signature);
}

// Parsed KeyObjects are cached per raw key, bounded at
// KEY_OBJECT_CACHE_LIMIT entries: when full, the oldest insertion is
// evicted, so a long-lived process verifying under many keys holds at
// most that many KeyObjects.
export const KEY_OBJECT_CACHE_LIMIT = 256;
const keyObjectCache = new Map<string, KeyObject>();

export function keyObjectCacheSize(): number {
  return keyObjectCache.size;
}

function keyObject(raw: Uint8Array): KeyObject {
  const x = Buffer.from(raw).toString("base64url");
  const cached = keyObjectCache.get(x);
  if (cached !== undefined) return cached;
  const key = createPublicKey({ key: { kty: "OKP", crv: "Ed25519", x }, format: "jwk" });
  if (keyObjectCache.size >= KEY_OBJECT_CACHE_LIMIT) {
    keyObjectCache.delete(keyObjectCache.keys().next().value!);
  }
  keyObjectCache.set(x, key);
  return key;
}

// ---- strict Ed25519: the point rule and the scalar rule (RFC 8032 §5.1) ----------
//
// One point rule (usableEd25519Key) for the public key A and the
// signature's R alike: canonical encoding, on the curve, not small-order.
// The scalar rule: S < L (RFC 8032 5.1.7 step 1). Both run before
// node:crypto, whose own verdict on a small-order R differs by runtime
// (node 22.23.1 accepts R = the identity with S = k*a mod L under an
// honest key; node 24.19.0 rejects it); mirrors the Elixir twin.

const ED_L = 2n ** 252n + 27742317777372353535851937790883648493n;

export function strictSignature(signature: Buffer): boolean {
  if (!Buffer.isBuffer(signature) || signature.length !== 64) return false;
  return leInt(signature.subarray(32)) < ED_L && usableEd25519Key(signature.subarray(0, 32));
}

function leInt(bytes: Buffer): bigint {
  let n = 0n;
  for (let i = bytes.length - 1; i >= 0; i--) n = (n << 8n) | BigInt(bytes[i]!);
  return n;
}

const ED_P = 2n ** 255n - 19n;
const ED_D =
  37095705934669439343138083508754565189542113879843219016388785533085940283555n;
const ED_SQRT_M1 =
  19681161376707505956807079304988542015446066515923890162744021073123829784752n;

// The literals, exposed so the self-check battery can re-derive each one
// from the curve definition (d = -121665/121666, sqrt(-1) = 2^((p-1)/4),
// L = 2^252 + c) and assert equality; a mistyped digit reds there.
export const ED25519_CONSTANTS = { p: ED_P, d: ED_D, sqrtM1: ED_SQRT_M1, l: ED_L } as const;

function modPow(base: bigint, exponent: bigint): bigint {
  let result = 1n;
  let b = base % ED_P;
  let e = exponent;
  while (e > 0n) {
    if (e & 1n) result = (result * b) % ED_P;
    b = (b * b) % ED_P;
    e >>= 1n;
  }
  return result;
}

export function usableEd25519Key(input: Uint8Array): boolean {
  if (!(input instanceof Uint8Array) || input.length !== 32) return false;
  const encoding = Buffer.from(input);
  const yRaw = encoding.readBigUInt64LE(0) | (encoding.readBigUInt64LE(8) << 64n) |
    (encoding.readBigUInt64LE(16) << 128n) | (encoding.readBigUInt64LE(24) << 192n);
  // RFC 8032 5.1.2: bit 255 carries the sign of x; the low 255 bits are y.
  const signX = ((yRaw >> 255n) & 1n) === 1n;
  const y = yRaw & ((1n << 255n) - 1n);

  if (y >= ED_P) return false; // non-canonical y

  const yy = (y * y) % ED_P;
  const denominator = (ED_D * yy + 1n) % ED_P;
  const x2 = ((yy - 1n) * modPow(denominator, ED_P - 2n)) % ED_P;

  // p = 2^255 - 19 is 5 mod 8: sqrt is a^((p+3)/8), corrected by sqrt(-1)
  // when z^2 = -a. (a^((p+1)/4) is INVALID for this p.)
  const z = modPow(x2, (ED_P + 3n) / 8n);

  let root: bigint | null;
  if ((z * z - x2) % ED_P === 0n) root = z;
  else if ((z * z + x2) % ED_P === 0n) root = (z * ED_SQRT_M1) % ED_P;
  else root = null;

  if (root === null) return false; // not on the curve
  // root == 0 happens iff y ∈ {1, p−1}: the identity (order 1) and the
  // order-2 point: non-canonical when sign-set, small-order when sign-clear;
  // both reject (mirrors the Elixir fix found by this mirror's torsion battery).
  if (root === 0n) return false;

  const rootOdd = root % 2n === 1n;
  const x = signX === rootOdd ? root : ED_P - root;
  return !smallOrder(x, y);
}

// x = 0 never reaches this test: it means root == 0, which
// usableEd25519Key already rejected, so an `x === 0n` clause here would be
// unreachable and untestable (mirrors the Elixir twin).
function smallOrder(x: bigint, y: bigint): boolean {
  const ySqrtM1 = (y * ED_SQRT_M1) % ED_P;
  return y === 0n || ySqrtM1 === x || ySqrtM1 === ED_P - x;
}
