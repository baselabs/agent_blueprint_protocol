# 0003: detached JWS signature envelope

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Verifier implementers use detached JWS to check artifact signatures with trusted keys.

Status: Accepted

## Context

Artifacts need producer authentication that standard tooling can verify,
without embedding payloads redundantly (the artifact IS the payload) and
without the package ever holding key material. An earlier design sketch
used a bespoke preimage form.

## Decision

Real detached JWS: RFC 7515 compact serialization + RFC 7797 `b64=false`
unencoded detached payload. Payload = JCS(signed_attributes) carrying
`algorithm`, `content_digest`, `created_at`, `key_id`, `purpose`;
protected header `{alg: Ed25519, kid, crit: ["b64"], b64: false}`:
A2A §8.4-aligned, verifiable by stock JOSE libraries.

The package verifies Ed25519 using caller-supplied trusted public keys.
Protocol section 6 defines algorithm succession.

## Consequences

Because `content_digest` is inside the signed attributes and the digest
covers revision, identity, extensions, and required fields, signatures
cannot be lifted across artifacts, revisions, or purposes; `key_id`
blocks key substitution. Verifiers reject small-order Ed25519 keys.

## Identifier compatibility

Revision 1 accepts both `EdDSA` and `Ed25519`; producers SHOULD emit
`Ed25519` ([RFC 9864](https://www.rfc-editor.org/rfc/rfc9864.html)).
`EdDSA` remains valid throughout revision 1. The signing input uses the
header as presented, so changing the spelling requires a signature over
those bytes. This spelling compatibility follows protocol §6;
algorithm succession follows that section's single rule.
