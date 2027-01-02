# Agent Blueprint Protocol: specification

This specification defines artifacts, verification rules, and conformance
for implementers of Agent Blueprint Protocol and hosts that consume its
results.

Status: normative protocol 1.0.

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD
NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be
interpreted as described in BCP 14 [RFC2119] [RFC8174] when, and only when, they appear in
all capitals, as shown here.

Keywords apply to what a conforming implementation (the Conformance clause) is required to
do; prose that describes the reference implementation without stating a requirement is
informative.

**The protocol is non-authorizing.** It validates structure, canonical
bytes, bounds, compatibility, and evidence. Protocol validity never
grants authority: a consuming host remains responsible for identity,
tenancy, live policy, effect ownership, execution, and evidence
retention. Every verification result (including a fully green one) is
evidence, never a decision.

## 1. Scope, non-goals, and terminology

Two release artifacts carry content digests:

- **Blueprint Core**: stable identity, typed ports, logical capability
  requirements, bounds, evidence commitments, registered extensions.
- **Deployment Manifest**: environment-local tool, principal, data,
  authority, effect, evaluation, and exact-build bindings for one
  Blueprint release digest.

The **Federation TaskEnvelope** carries task identity, state and references
to the release digests. Native task fields and extension metadata carry
the envelope as defined in the federation profile (§11).

Deliberately out of scope (host-owned): runtime kernel, live authority
and grants, effect admission/replay/recovery, product schemas, transport
clients, billing, evaluation truth. The reference implementation is an inert library (§16).

### Terminology

- **Artifact**: a Blueprint, Deployment Manifest, or Federation TaskEnvelope
  value with its exact canonical bytes. A Blueprint or Deployment Manifest
  has a content digest over its covered members. The digest member,
  signatures, and attestations are excluded from that input.
- **Host**: the consuming runtime. Every non-establishment obligation
  in this protocol belongs to a host, and a green result never
  transfers one to the package.
- **Deny**: the fail-closed outcome: a typed error code with subject
  and optional detail. A deny is never a repair and never a silent
  skip; where this document states a requirement as a deny, the
  requirement is absolute (MUST-level) and the error code named is the
  code that enforces it.
- **Quarantine**: retain byte-exactly without validating or executing:
  an unknown optional extension's payload round-trips, is typed as
  unscanned, and confers no portability claim.
- **Clamp**: a record of effective narrowing. Operational narrowing emits
  evidence. Protected narrowing denies by default and emits evidence when
  the host explicitly acknowledges it.
- **Ceiling vs bound**: operational bounds are magnitude limits that
  narrow pointwise; protected ceilings are ordinal-lattice positions
  (classification, disclosure, effect impact, authority, approval) that
  never widen and deny narrowing by default (both in the evolution
  laws). A parse ceiling is neither: it is a tighten-only decoder
  limit, never an intersection input.
- **Evidence**: a structured observation about bytes or structure:
  per-surface check results, clamp records, and the non-empty
  `not_verified` set naming what was NOT established. Evidence is
  input to a host decision; it is never a decision.
- **Portability**: the property that an artifact carries no
  environment-bound values (secrets, keys, grants, tenant ids,
  endpoints, engine ids); enforced structurally and honestly limited
  (the portability section).
- **Posture**: the declared stance of a surface: fail-closed (deny),
  acknowledge-and-record (clamp with evidence, or a typed notice), or
  opt-in (a host-supplied policy).
- **Authored channel**: the validated critical-extension path by which a
  producer-declared critical extension body, validated against a
  digest-pinned host schema, is treated as authored content and spared
  the generic value-shape heuristics. The member-name portability check
  still applies, and the body remains covered by the artifact digest.

## 2. Artifacts and the closed world

Both artifacts MUST decode as JSON objects under the bounded ceilings
(depth, members, items, nodes, string bytes, key bytes, number lexemes:
the ceiling family). Decoding MUST be fail-closed under the pinned
failure precedence: unknown member → missing required → type →
constraint → cardinality → nested → cross-field hooks.

The registries are closed worlds: the exact member sets the shipped
tables define:

- **Blueprint Core (18 members).** Required: `blueprint_id`,
  `protocol_revision`, `producer`, `release_number`,
  `capability_requirements`, `input_ports`, `output_ports`,
  `output_contract`, `triggers`, `ceilings`, `classification_ceiling`,
  `effect_intents`, `evaluation_assertions`, `extensions`,
  `required_core_fields`, `content_digest`. Optional: `signatures`,
  `attestations`.
- **Deployment Manifest (19 members).** Required: `protocol_revision`,
  `blueprint_release`, `scope_projection`, `tool_bindings`,
  `data_bindings`, `authority_requirement`, `effect_owner`,
  `signer_custody`, `eligibility`, `model_policy`, `host_bounds`,
  `lifecycle`, `build_identities`, `evaluation_binding`, `extensions`,
  `required_core_fields`, `deployment_digest`. Optional: `signatures`,
  `attestations`.

Every core member addition MUST be accompanied by a protocol revision
increment: an older consumer rejects an unknown member, so the
vocabulary can only evolve at a revision boundary. Protocol revisions and verification semantics are separate axes (§7).
Release package versions do not appear in the artifact grammar.

A complete, valid Blueprint as it travels on the wire (the conformance
corpus's `blueprint-decode-valid` case, byte-exact; every fenced
JSON example in this specification is a corpus case):

```json-corpus:blueprint-decode-valid
{"blueprint_id":"example.demo/echo","capability_requirements":[{"approval_trait":"none","argument_schema":{"type":"object"},"authority_trait":"none","classification_ceiling":"internal","impact_class":"ordinary","operation_family":"example.demo.read_shape","operation_kind":"read","result_schema":{"type":"object"}}],"ceilings":{"max_attempts":3,"max_concurrency":2,"max_cost":{"amount":1000,"currency":"USD"},"max_depth":8,"max_descendants":64,"max_elapsed_ms":60000,"max_fan_out":4,"max_tokens":100000},"classification_ceiling":"internal","content_digest":"sha-256:b1Aw4cU5AbV9k8bdbZkRCsySDHGpTAwB-aQm57Wh7B8","effect_intents":[{"impact_class":"ordinary","logical_operation":"record_summary","operation_kind":"mutation"}],"evaluation_assertions":[{"kind":"output_schema","port":"result","schema":{"type":"object"}}],"extensions":{"critical":{},"optional":{}},"input_ports":[{"classification_ceiling":"internal","name":"request","required":true,"schema":{"type":"object"}}],"output_contract":{"classification_ceiling":"internal","port":"result"},"output_ports":[{"classification_ceiling":"internal","name":"result","required":true,"schema":{"type":"object"}}],"producer":{"created_at":"2026-08-20T00:00:00Z","identity":"example.demo","toolchain":"example.demo.toolchain"},"protocol_revision":1,"release_number":1,"required_core_fields":[],"triggers":["manual"]}
```

### Member grammar: Blueprint Core (18 members)

Cardinality `1` members are required; `0..1` members are optional. The failure precedence
is the pinned closed-world order: unknown member → missing required → type → constraint →
cardinality → nested → cross-field hooks. Every sub-member listed inside an object/array
type is required unless marked `(opt)`.

The machine-readable grammar artifacts (CDDL under `spec/grammar/`, with the derived JSON
Schema beside them) are bound to these tables by the grammar-derivation gate: root member
sets and required flags are cross-read against the compiled registries, and the corpus
goldens validate under the derived schemas. The derived schemas close the artifact root;
sub-object closure and cross-member hooks remain the reference implementation's to
enforce.

| Member | Card. | Type | Constraints |
|---|---|---|---|
| `blueprint_id` | 1 | string | value: producer-qualified name |
| `capability_requirements` | 1 | array<object{ operation_family:string; argument_schema:custom; result_schema:custom; operation_kind:enum(computation\|mutation\|read); impact_class:enum(authority\|money\|ordinary\|secret); classification_ceiling:enum(confidential\|internal\|public\|restricted); approval_trait:enum(human_required\|none\|separated_human_required); authority_trait:enum(external_authority_required\|local_policy\|none) }> | max 64, unique by operation_family |
| `ceilings` | 1 | object{ max_attempts:integer; max_concurrency:integer; max_depth:integer; max_descendants:integer; max_elapsed_ms:integer; max_fan_out:integer; max_tokens:integer; max_cost:object{ amount:integer; currency:string } } | - |
| `classification_ceiling` | 1 | enum(confidential\|internal\|public\|restricted) | - |
| `effect_intents` | 1 | array<object{ logical_operation:string; operation_kind:enum(computation\|mutation\|read); impact_class:enum(authority\|money\|ordinary\|secret) }> | max 64, unique by logical_operation |
| `evaluation_assertions` | 1 | array<custom> | max 128, `output_schema` names an output port |
| `extensions` | 1 | custom | - |
| `input_ports` | 1 | array<object{ name:string; schema:custom; classification_ceiling:enum(confidential\|internal\|public\|restricted); required:boolean }> | max 64, unique by name |
| `output_contract` | 1 | object{ port:string; classification_ceiling:enum(confidential\|internal\|public\|restricted) } | - |
| `output_ports` | 1 | array<object{ name:string; schema:custom; classification_ceiling:enum(confidential\|internal\|public\|restricted); required:boolean }> | max 64, unique by name |
| `producer` | 1 | object{ identity:string; created_at:string; toolchain:string } | - |
| `protocol_revision` | 1 | integer | value: positive integer |
| `release_number` | 1 | integer | value: positive integer |
| `required_core_fields` | 1 | array<string> | unique by value |
| `triggers` | 1 | array<enum(condition\|delegated\|evaluation\|manual\|schedule)> | min 1, unique by value |
| `signatures` | 0..1 | array<custom> | max 16 |
| `attestations` | 0..1 | array<any> | max 16 |
| `content_digest` | 1 | string | value: tagged digest |

### Member grammar: Deployment Manifest (19 members)

Cardinality `1` members are required; `0..1` members are optional. The failure precedence
is the pinned closed-world order: unknown member → missing required → type → constraint →
cardinality → nested → cross-field hooks. Every sub-member listed inside an object/array
type is required unless marked `(opt)`.

The machine-readable grammar artifacts (CDDL under `spec/grammar/`, with the derived JSON
Schema beside them) are bound to these tables by the grammar-derivation gate: root member
sets and required flags are cross-read against the compiled registries, and the corpus
goldens validate under the derived schemas. The derived schemas close the artifact root;
sub-object closure and cross-member hooks remain the reference implementation's to
enforce.

| Member | Card. | Type | Constraints |
|---|---|---|---|
| `blueprint_release` | 1 | object{ blueprint_id:string; release_number:integer; content_digest:string } | - |
| `build_identities` | 1 | array<object{ kind:enum(adapter\|build\|extension\|package); name:string; version:string; digest:string }> | max 128, min 1, unique by name |
| `data_bindings` | 1 | array<object{ logical_dataset:string; classification_ceiling:enum(confidential\|internal\|public\|restricted); as_of:object{ mode:enum(none\|required); max_age_ms:custom } }> | max 64, unique by logical_dataset |
| `effect_owner` | 1 | object{ adapter_identity:string; idempotency:object{ key_derivation:enum(host); recovery:enum(authoritative\|none) } } | - |
| `eligibility` | 1 | object{ owner:custom; beneficiary:custom; runtime_principal:custom } | - |
| `evaluation_binding` | 1 | object{ adapter_identity:string; corpus:object{ name:string; digest:string } } | - |
| `extensions` | 1 | custom | - |
| `host_bounds` | 1 | object{ approval_trait:enum(human_required\|none\|separated_human_required); authority_trait:enum(external_authority_required\|local_policy\|none); classification_ceiling:enum(confidential\|internal\|public\|restricted); disclosure_ceiling:enum(detail\|full\|none\|summary); effect_impact_ceiling:enum(authority\|money\|ordinary\|secret); max_attempts:integer; max_concurrency:integer; max_cost:object{ amount:integer; currency:string }; max_depth:integer; max_descendants:integer; max_elapsed_ms:integer; max_fan_out:integer; max_tokens:integer } | - |
| `lifecycle` | 1 | object{ state:enum(active\|draft\|retired); activated_at (opt):string; retired_at (opt):string } | - |
| `model_policy` | 1 | object{ allowed_model_roles:array<string>; max_tokens:integer; max_cost:object{ amount:integer; currency:string } } | - |
| `protocol_revision` | 1 | integer | value: positive integer |
| `required_core_fields` | 1 | array<string> | unique by value |
| `scope_projection` | 1 | object{ adapter_identity:string } | - |
| `signer_custody` | 1 | enum(external_kms\|holder_edge\|host_managed) | - |
| `tool_bindings` | 1 | array<object{ logical_operation:string; adapter_identity:string; descriptor_digest:string; schema_digest:string; attested_at:string }> | max 128, unique by logical_operation |
| `signatures` | 0..1 | array<custom> | max 16 |
| `attestations` | 0..1 | array<any> | max 16 |
| `deployment_digest` | 1 | string | value: tagged digest |
| `authority_requirement` | 1 | object{ adapter_identity:string; profile_identity:string } | - |

ABP assigns no meaning to `adapter_identity` or `profile_identity`; a host resolves them, and ABP evaluates neither an agreement nor an authorization decision.

Every `max_cost.amount`, including Blueprint `ceilings`, Deployment
`host_bounds`, and `model_policy`, is an integer count of millionths
(10^-6) of one unit of the currency named by `currency`. The currency is a string of three uppercase letters matching `[A-Z]{3}`; verifiers check that pattern, and the currency's meaning is ISO 4217. The scale never depends on the
currency's minor-unit exponent. Thus `amount: 1000, currency: "USD"` means
0.001 USD, with no floating-point amount.

`as_of` is exactly `none` with a null age, or `required` with a positive integer age in milliseconds.

### Identifier and timestamp profiles

The following ABNF uses ASCII code points. Each identifier or qualified
name is at most 512 UTF-8 bytes. These productions apply only to members
whose grammar names that profile; arbitrary port names and nonempty build
identity strings are not silently restricted to it.

```abnf
lower = %x61-7A
digit = %x30-39
identifier = (lower / digit) *(lower / digit / "." / "_" / "-")
producer-qualified-name = identifier "/" identifier
namespace-part = (lower / digit) *(lower / digit / "." / "-")
namespace = namespace-part "/" namespace-part
```

`producer.identity` uses `identifier`; `blueprint_id` uses the qualified
name. Federation identifier fields use `identifier`. Namespace decoding
uses the last production, at most 512 bytes; registration additionally
applies the stricter MCP-compatible label rules in protocol §8. Corpus references:
`blueprint-decode-valid`, `federation-decode-valid`, and the namespace
cases on `extension.resolve`.

`created_at`, binding `attested_at`, and lifecycle timestamp members use a
calendar-valid RFC 3339 profile: exactly `YYYY-MM-DDTHH:MM:SSZ`, four-digit
year, uppercase `T` and `Z`, whole seconds, no offset, fraction, leap second,
or zone annotation. Decoding checks timestamp format. Standalone signature
verification and permissive reconciliation authenticate signature
`created_at`. Strict import also compares it to the host clock, maximum
signature age and signing key validity (§13).

### Decoder limits

| Name | Maximum |
|---|---|
| `bytes` | 5,000,000 |
| `depth` | 64 |
| `members` | 1,000 |
| `items` | 10,000 |
| `nodes` | 200,000 |
| `string` | 100,000 UTF-8 bytes |
| `key` | 1,000 UTF-8 bytes |
| `number_lexeme` | 64 bytes |

`members` and `items` apply per container; `nodes` applies to the entire
value. An override MUST be a positive integer no larger than the maximum.
A ceiling failure is `ceiling:<name>`. The `bounds.new`, `json.decode`, and
`canonicalization.encode` exact-bound and maximum-plus-one cases certify
these rules. Every string is valid Unicode; no normalization is performed.

Equality compares code points exactly. String ordering uses code-point
order (equivalently UTF-8 byte order for valid scalar values), while JCS
object-key sorting uses UTF-16 code units as required by RFC 8785.
The grammar-defined identifiers above are ASCII. Arbitrary JSON strings
and free string members can contain other Unicode scalar values.

## 3. Bytes

- **Encoding:** interchange bytes MUST be UTF-8 JSON within the decoder
  ceilings. Duplicate members MUST deny `duplicate_member` (I-JSON);
  trailing bytes MUST deny `trailing_bytes`.
- **Integer window:** a pure-digit lexeme above ±(2^53−1) decodes as a
  float iff that double's canonical ECMAScript serialization reproduces
  the lexeme byte-exactly; every other above-bound lexeme MUST deny
  `number_not_double_expressible`. Core fields are integer-typed by
  schema: a float-tagged window value in a core field MUST deny
  `invalid_type`.
- **base64url:** unpadded, exact alphabet; padded input MUST deny
  `base64url_padded`, non-alphabet input MUST deny `base64url_invalid`.
- **Canonicality:** interchange bytes MUST already be canonical;
  decode → re-encode → byte-compare; non-canonical bytes MUST deny
  `non_canonical_bytes` before any semantic read, and digests MUST be
  computed only over the exact received bytes.

The byte ceiling is checked first; containers check depth after an opening
delimiter has a following token, then check completed members or elements
in order (cardinality, key size, nodes, number or string size), reject
duplicates at object close, and reject trailing bytes before root node or
scalar checks; a missing or invalid value delimiter is a syntax error
before that value's sink checks.

## 4. Canonicalization

The canonical form MUST be RFC 8785 JSON Canonicalization Scheme:

- No whitespace between tokens (§3.2.1).
- Control characters U+0000 to U+001F escaped as lowercase `\uXXXX` except
  the five short escapes; `"` and `\` escaped; a lone surrogate denies
  (§3.2.2.2).
- Numbers per ECMA-262 7.1.12.1 including the Note 2 enhancement:
  `1.0 → "1"`, `1.0e22 → "1e+22"`, `-0.0 → "0"`, `5.0e-324 → "5e-324"`,
  `1.7976931348623157e308 → "1.7976931348623157e+308"`; NaN and Infinity
  deny (§3.2.2.3). The emitted numeric token MUST fit the configured
  `number_lexeme` ceiling, including any sign, decimal point, or exponent.
- Object members sorted as UTF-16 code units compared as unsigned
  integers (§3.2.3), NOT by UTF-8 byte order: for `U+FF3A` vs
  `U+10000`, UTF-16 order puts `U+10000` first.

On the conformance `canonicalization.encode` surface, input JSON is decoded
under the profile maxima before encoder bounds are applied.

## 5. Digest

```
digest_bytes = SHA-256( UTF8(domain_separator) || zero_octet || preimage_bytes )
```

For artifact content digests, `preimage_bytes` is the UTF-8 JCS encoding
of the artifact object with `content_digest` (or `deployment_digest`),
`signatures`, and `attestations` removed. It covers extensions and
unknown-but-optional extension payloads retained verbatim. For checked
calls, §10 defines the preimage bytes for arguments, commitments, and results.

| Purpose | Separator |
|---|---|
| Blueprint content | `agent-blueprint-protocol/blueprint-content` |
| Deployment content | `agent-blueprint-protocol/deployment-content` |
| Federation envelope | `agent-blueprint-protocol/federation-envelope` |
| Signature (reserved; not part of the signing input, §6) | `agent-blueprint-protocol/signature` |
| Extension schema | `agent-blueprint-protocol/extension-schema` |
| Extension registry | `agent-blueprint-protocol/extension-registry` |
| Conformance report | `agent-blueprint-protocol/conformance-report` |
| Corpus index | `agent-blueprint-protocol/corpus-index` |
| Full checked artifact | `agent-blueprint-protocol/artifact-snapshot` |
| Signer fingerprint | `agent-blueprint-protocol/signer-fingerprint` |
| Strict import policy | `agent-blueprint-protocol/import-policy` |
| Strict import inputs | `agent-blueprint-protocol/import-input` |
| Binding schema pair | `agent-blueprint-protocol/binding-schema` |
| Procedure inventory | `agent-blueprint-protocol/procedure-inventory` |
| Checked call argument bytes | `agent-blueprint-protocol/call-argument` |
| Checked call input commitment | `agent-blueprint-protocol/call-input` |
| Checked call result | `agent-blueprint-protocol/call-result` |

Separators carry no version token: `protocol_revision` is itself a
covered member. The wire form MUST be the self-identifying tagged string
`sha-256:<43-char unpadded base64url>`, never a bare hex blob; an
unknown algorithm tag MUST deny `digest_algorithm_unsupported`, a
malformed body MUST deny `digest_encoding_invalid`. The algorithm succession
rule is defined below (protocol §6).

## 6. Signature envelope

Signatures are detached and evidence-only. Artifact signature entries
MUST NOT embed keys; verification uses caller-supplied public keys.
An entry has exactly `protected` (the header object), `signed_attributes`
(the attributes object), and `signature` (unpadded base64url of 64 bytes).
The protected member is an object on this wire, not a compact-JWS string;
the compact form derives its protected segment from that object’s JCS bytes.

The `signature.verify` algorithm cases pin this shape.

- Format: RFC 7515 compact + RFC 7797 `b64=false` unencoded detached
  payload. The protected header has exactly `alg`, `kid`, `crit: ["b64"]`,
  and `b64: false`. Revision 1 verifiers MUST accept exactly `EdDSA` and
  `Ed25519` as `alg` values; producers SHOULD emit `Ed25519`, the fully
  specified identifier registered by [RFC 9864](https://www.rfc-editor.org/rfc/rfc9864.html).
  `EdDSA` remains valid throughout revision 1. Other strings, including
  case variants and `Ed448`, deny `signature_algorithm_unsupported`.
  The header as presented participates in the signing input: changing
  only its algorithm spelling invalidates the signature.
  An identifier alias for the same algorithm is not algorithm succession.
  A new signature or digest algorithm requires a new protocol revision
  and a verification-semantics increment.
- `signed_attributes = {algorithm, content_digest, created_at, key_id,
  purpose}` with `purpose` one of `blueprint` | `deployment` |
  `federation-envelope`. The signing input is the RFC 7797 §3 input
  `ASCII(BASE64URL(JCS(protected))) || "." || JCS(signed_attributes)`,
  where `protected` is the exact four-member header; no digest domain
  separator is part of it. A producer whose protected-header segment is
  not the JCS serialization of that header produces a signature that
  MUST deny `signature_not_verified`.
- `key_id` MUST be a nonempty string and `kid` MUST equal it. Periods are
  permitted: RFC 7797 §5.1 governs this detached payload; §5.2's period
  restriction applies to unencoded non-detached compact payloads. Other
  signature shape, canonicality, and artifact portability checks still apply.
- Because the digest covers `protocol_revision`, identity members,
  extensions, and `required_core_fields`, a signature cannot be lifted
  onto a different artifact, revision, or purpose; `key_id` prevents key
  substitution. A `key_id` matching no supplied key MUST halt verification
  with `signature_key_unsupported`, including during reconcile; the
  package performs no key discovery, fetch, or trust selection.
- The attestation kind registry is empty; a nonempty attestation array
  denies `attestation_malformed`.
- A supplied key whose `key_id` matches but which is not a usable
  Ed25519 public key (not exactly 32 bytes, a non-canonical encoding
  (y ≥ p, or x = 0 with the sign bit set), an encoding that decodes to
  no curve point, or a small-order point (any of the eight 8-torsion
  points, the identity and the order-2 point included)) MUST deny
  `signature_algorithm_unsupported` when no matched key is usable.
  `signature_key_unsupported` is reserved for a `key_id` that matches
  no supplied key.
- This protocol's strict verification profile: before any curve
  arithmetic, the signature's first half R MUST satisfy the same point
  rule as the public key (canonical encoding, decodes to a curve point,
  not small-order), and its second half S, read as a little-endian
  integer, MUST be less than the group order L = 2^252 +
  27742317777372353535851937790883648493. A signature failing either
  rule MUST deny `signature_not_verified`, whatever the cryptographic
  backend would conclude. RFC 8032 §5.1.7 specifies the S < L range
  check; canonical encoding and small-order rejection above are this
  protocol's profile. Verification MUST use the cofactorless equation
  [S]B = R + [k]A. Mixed-order points with nonzero prime-order components
  satisfy the point rule; the cofactored equation is insufficient. Under an honest key, R = the identity with
  S = k·a mod L satisfies that equation; only the key holder can build
  it, and this rule denies it.
- Order of the checks. (1) The envelope parses: exactly the three
  entry members; the exact four-member protected header, where an `alg`
  string other than `EdDSA` or `Ed25519` denies `signature_algorithm_unsupported`
  and any other header violation `signature_malformed`; the exact
  five signed attributes, where an `algorithm` string other than
  `Ed25519` denies `signature_algorithm_unsupported` and any other
  attribute violation `signature_malformed`; `kid` equal to `key_id`;
  and a signature body that decodes (unpadded base64url) to exactly
  64 bytes; all else `signature_malformed`. (2) The key facts: with no
  supplied key for the `key_id`, `signature_key_unsupported`; with
  matched keys none of which is usable, `signature_algorithm_unsupported`,
  whatever the well-formed 64-byte signature (an all-zero signature
  under a small-order key included). (3) The strict signature rule on R
  and S. (4) The equation. When several keys share the `key_id`, the
  unusable ones are set aside and the signature verifies if any usable
  one verifies it.

A second `signatures` entry naming the same `key_id` as an earlier entry
in the same Blueprint or Deployment denies `invalid_constraint` during
structure validation. A successful standalone signature verification
returns its verified signed attributes, including purpose and content digest.

`created_at` is signed and format-checked as a valid RFC 3339 Z-form
whole-second timestamp. Standalone signature verification and permissive
reconciliation leave time validity to the host. Strict import compares
the timestamp to the host clock and signing-key validity (§13).

## 7. Evolution and negotiation

`protocol_revision` is a digest-covered body member. Strict import supports
revisions 1 and 2 for Blueprint and Deployment artifacts. A host declares an
explicit set of supported revisions for each artifact side. An unsupported or
unimplemented revision MUST deny `protocol_revision_unsupported`.
Required fields use the implemented vocabulary for the declared revision.
Binding requires equal Blueprint and Deployment revisions. Revision 2 is
opt-in and keeps the revision 1 member vocabulary. It adds the binding schema
preimage (§10) and per-call meaning of `model_policy` (§13). Other behavior
continues to use its existing revision.

`required_core_fields` is the producer's declaration of which covered
core members a consumer must honor. Three checks, all fail-closed:
every entry names a known core member (`required_core_field_unsupported`),
is digest-covered (`required_core_field_not_digest_covered`: an
evidence-only member laundered into a requirement is a tamper blind
spot), and is in the consumer's supported set.

### Extension criticality

For each `namespace → {criticality, payload}` in `extensions`, the
outcomes in this table are absolute requirements (MCP metadata registrations
also satisfy the lowercase, at-least-two-prefix-label rules (protocol §8)):

| Registry state | Declared critical | Declared optional |
|---|---|---|
| unregistered | deny `extension_unknown_critical` | retained verbatim, quarantined, never executed |
| reserved | deny `extension_unknown_critical` | retained verbatim; typed notice |
| active, criticality matches | supported | retained and executable |
| active, criticality mismatch | deny `extension_criticality_conflict` | deny `extension_criticality_conflict` |
| deprecated, criticality matches | supported + `extension_deprecated` notice | retained + `extension_deprecated` notice |
| deprecated, criticality mismatch | deny `extension_criticality_conflict` | deny `extension_criticality_conflict` |
| retired | deny `extension_retired` | retained verbatim with `extension_retired` notice |

An unknown optional extension MUST round-trip byte-exactly (`decode →
to_value → encode` is a fixed point). Lifecycle
asymmetry: optional→critical promotion requires a revision increment;
demotion does not. A retired namespace MUST never be reused.

### Verification semantics and census (normative)

Two independent identities govern a verifier release. **Census** is the record of what the release certifies: the conformance corpus digest and the extension-registry digest. Census growth, meaning added corpus cases and added or widened registry entries, MUST NOT alter verdicts
for inputs certified under a released census at the same verification-semantics version. **Verification semantics** is the release's computational meaning for previously-certified inputs: canonicalization, digest computation, decode verdicts, bounds computation, negotiation
outcomes, and signature verification behavior. A security correction or registry change that moves a verdict is a verification-semantics change. A release that changes verification semantics MUST name it by incrementing the release's semantics version (the reference
implementation carries it in its release manifest), and its release history MUST record the increment and prior-census equivalence or divergence; a release whose semantics version is unchanged MUST produce, for every input certified under a prior census of the same semantics
version, the same verdict that prior release produced. A registry change that alters negotiation outcomes for previously-certified artifacts (for example a newly registered critical namespace flipping `extension_unknown_critical` denials to supported) is a verification-semantics
change; registry census growth that moves no previously-certified artifact's verdict is not. The two axes are independent of `protocol_revision`, which governs what artifacts may say; one event may move more than one axis.

Verification-semantics version 5 tightens revision, bounds, timestamp,
and predicate validation and improves the precision of evidence for
binding observations and federation receipts. Protocol revision remains 1.
The release manifest records the verdict comparisons for prior censuses.

Verification-semantics version 6 adds checked artifacts, strict import,
and call checks. Strict import compares host-pinned signatures, lifecycle,
release, negotiation, and binding evidence. Protocol revision 2 opt-in
adds exact adapter schema linkage and per-call model policy checks.
Prior-census verdicts are compared through their original entry points
and recorded in the release manifest.

Released identities are immutable: a published digest, corpus, registry,
manifest, or release-history row is never mutated in place; a correction
is a new release. The evidence boundary: semantics equivalence between
two releases is certified over the released censuses (per-case verdict
replay), never over the input space at large.

## 8. Extension registry

Namespace form: reverse-DNS-plus-path (`com.example.vendor/record`), lowercase, one `/`, length-ceilinged, and
not parseable as an absolute URI with a network authority (a namespace can never double as an endpoint).
Registry content is release-governed data. The reference implementation compiles it into both libraries; that
packaging choice is informative. The governance-canonical SOURCE is the specification tree's registry document
(`spec/registry/registry.json`), bound to both compiled twins and the corpus index by the registry equality
gate. The shipped protocol registrations are:

| Namespace | Owner | Criticality | State |
|---|---|---|---|
| `com.example/federation` | Agent Blueprint Protocol | critical | deprecated |
| `io.github.baselabs/federation` | Agent Blueprint Protocol | critical | active |
| `io.github.baselabs/procedure` | Agent Blueprint Protocol | critical | active |

The active federation namespace is `io.github.baselabs/federation`, with
A2A declaration URI
`https://baselabs.github.io/agent_blueprint_protocol/extensions/federation`.
It pins the same schema as `com.example/federation`. Verifiers accept both
namespaces and both carriage keys; producers SHOULD use the active one.

The deprecated namespace remains supported with `extension_deprecated`
and is never retired in the 1.x line. A carrier containing both supported
keys denies `federation_mapping_conflict`.

Registration of a namespace carried as an MCP `_meta` key MUST satisfy [MCP revision 2026-07-28's key
grammar](https://modelcontextprotocol.io/specification/2026-07-28/basic#_meta): this registry requires at least two prefix labels, each
starting with a lowercase letter, ending with a lowercase letter or digit, and containing only lowercase letters, digits, or hyphens; the
nonempty name starts and ends with a lowercase letter or digit and permits lowercase letters, digits, hyphens, underscores, and dots inside.
These lowercase and two-label restrictions are stricter than the MCP grammar. Prefixes whose second label is `mcp` or `modelcontextprotocol`
are reserved. The registry applies these rules at registration, without narrowing revision 1 artifact decoding.

The shipped registry contains the protocol-owned federation and procedure registrations.
Hosts supply product and third-party registrations through negotiation support:
a namespace-keyed registry with criticality, lifecycle state, and schema digest,
plus the schema documents they hold. An unshipped third-party namespace
uses that host entry. Namespaces beginning with `io.github.baselabs/` or
`io.github.baselabs.` require a compiled registration.

For a compiled entry, a host can supply lifecycle state but MUST NOT change its
criticality or schema pin. Both implementations expose this registration surface.

Critical-extension bodies validate only against a host-supplied schema whose digest
matches the registry's `schema_digest`; a missing schema denies
`extension_schema_unavailable`, a mismatched digest denies
`extension_schema_digest_mismatch`. Entry changes are owner-made, changelog-recorded, and
ADR-recorded.

The registry's own digest is bound into the corpus index but not into artifact digests: an
artifact must remain verifiable against a registry that legitimately gained entries after
it was produced; hosts wanting pinning SHOULD use `build_identities`.

### Procedure identity namespace

`io.github.baselabs/procedure` is owned by Agent Blueprint Protocol. It is
critical and active, with `promoted_at_revision: null`. Its schema pin is
the extension-schema digest of `spec/grammar/derived/procedure.schema.json`.

The CDDL grammar in `spec/grammar/procedure.cddl` defines the closed body. The typed
decoder applies unknown member, missing member, type, constraint, cardinality,
nested and cross-field checks in that order. This body always receives the
strict portability scan, even when authored or validated as a critical extension.

The registry defines this payload for Deployment Manifests only. A Blueprint
carrying the namespace in either `extensions.critical` or `extensions.optional`
denies `extension_payload_forbidden` during negotiation, before lifecycle or
criticality checks, with subject `["extensions"]`. Reconcile prefixes that
subject with `"blueprint"` and denies before binding.

Profiles are inline and commit to host-defined roles, allowed forms and bases,
cardinalities, total configuration schemas, exact version fields, coverage and
relations. The host accepts profiles by their plain SHA-256 over JCS digest.
The protocol ships no roles or profiles. Instance ids and (role, identity)
pairs are unique. Build references resolve to revision 1 `build_identities`.

Relations resolve to declared instances and form an acyclic graph. `covers`
never exempts a covered instance from attribution and transitive comparison.
Every declared instance of a covered role requires a `part_of` bind to an
instance whose role covers it. When an explicit rule declares a relation,
every bind with that relation MUST resolve to its declared target and count
toward its cardinality.

Host documents have a mandatory `type` and a 256-bit nonce, spelled as 64
lowercase hexadecimal characters or 43 canonical unpadded base64url characters.

Configuration, enrollment, contract, environment and principal enrollment use
respectively the types `agent-blueprint-protocol/procedure-configuration`,
`agent-blueprint-protocol/procedure-enrollment`,
`agent-blueprint-protocol/procedure-contract`,
`agent-blueprint-protocol/procedure-environment` and
`agent-blueprint-protocol/procedure-principal-enrollment`.

A contract document describes a service's interface, and an enrollment document records a principal's or a service's enrollment with the host;
neither is an agreement between parties, and ABP evaluates neither. Their commitments are plain SHA-256 over JCS. Every committed document is
supplied, keyed by its recomputed digest. Decimal fields use fixed-scale integers. Digest and instance references are instance `binds` relations,
never document strings. The bounded schema dialect remains unchanged. After local `$ref` resolution, configuration schema roots are closed objects
with `type: object`, `additionalProperties: false` and every property required. All nested object schemas also close their objects and require
every member. `exact` members satisfy the revision 1 exact-version predicate.

Verification is an import binding stage, available standalone and in reconcile. In order
it checks input shape, the Deployment digest, critical namespace presence, the typed body
and portability, profile validity and acceptance, declaration conformance, committed
documents with their schemas and exactness, unchanged revision 1 build compatibility over
`inventory.builds`, child Deployment decoding with their digests, profiles and graph
bounds, inventory binding to the manifest and attempt, and exact instance pairing.

Reconcile requires procedure inputs whenever the namespace is critical and runs the
procedure stage during binding. A denial halts the import.

The inventory carries `builds`, `instances`, `manifest_digest` and `attempt`.
`instances` contains observations in the declaration's instance shape.

The verifier pairs each declaration by instance id and compares identity,
provenance and relations. It compares the inventory's `manifest_digest` to
the recomputed Deployment digest and its `attempt` to the supplied attempt
commitment. The execution-boundary commitment identifies the host's selected
measurement boundary.

Every pairing failure, absent child or document, copied inventory, extra or
ambiguous observation denies `binding_incomplete`. Declaration faults,
document schema or exactness failures, cycles and graph-limit violations deny
`invalid_constraint`; role-count failures deny `invalid_cardinality`.

Document faults name the document member in the subject. Pairing denials
append the first differing member path in UTF-8 byte order, using member
names. Structural and digest syntax failures retain their existing codes. A
child Deployment whose declared digest differs from its bytes denies
`digest_mismatch`. The `compatibility_*` codes arise only from the unchanged
`build_identities` check.

The subject, trigger and host action remain part of each error code’s meaning.
The procedure stage uses the closed 1.x code vocabulary and core
`protocol_revision` 1. Its cases extend the conformance census.

The bounds are 256 instances, 128 roles, 16 relations per instance, 16 covered
roles per role, 64 ordered composition members, depth 8 including the root,
256 manifests in the closure, 1,024 observations and schema complexity 512.
Host inputs admit at most 255 children, 1,024 documents and 256 accepted profiles.
Exceeding these input-shape limits denies `invalid_type`. Unreferenced children
are ignored; referenced children are decoded and validated once per digest.

Composition hashes literal child references, constructed child-first. Shared
children are allowed; a digest repeated on a path denies.

The `import_point` input identifies a `before_send` or `returned` import. For returned runs the
host rebuilds documents using reported values and the same nonce. Evidence
records the profile digest, attempt commitment, execution-boundary commitment,
import point, per-instance basis and assurance, validity statements and member digests.
Validity is decoded and digest-covered without comparison to a clock.

`identity_validity`, `observer_trust`, `measurement_freshness`,
`evidence_authenticity`, `holder_assertion_truth`, `configuration_execution` and
`service_implementation` remain unverified. Evidence contains no document contents.
A consumer lacking the namespace denies `extension_unknown_critical`.

## 9. Bounds algebra

Two bound families, never conflated with parse ceilings (those are
tighten-only decoder limits):

- **Operational** (8 members, all REQUIRED; absent is
  `missing_ceiling`, never infinity): `max_attempts`,
  `max_concurrency`, `max_cost`, `max_depth`, `max_descendants`,
  `max_elapsed_ms`, `max_fan_out`, `max_tokens`. Pointwise narrowest
  meet; every narrowing MUST emit clamp evidence.
- **Protected** (5 members: `classification_ceiling`,
  `disclosure_ceiling`, `effect_impact_ceiling`, `authority_trait`,
  `approval_trait`): ordinal lattices (plus set-monotone markers
  `{pci, phi}` on classification). Narrowing a protected bound MUST
  deny `protected_bound_clamp_denied` by default; a host MAY opt into
  an acknowledge posture, which MUST always record evidence.
  Obligation families (authority, approval, effect impact) meet at the
  STRICTEST value; markers are retained regulatory obligations whose
  effective set is the UNION of sources; dropping one is a widening.
  Despite its name, `effect_impact_ceiling` is an obligation: the strictest
  value wins. It does not cap what a Blueprint declares. A Blueprint
  declaring `secret` with deployment and host values `ordinary` produces
  effective `secret`, no clamp, even under the deny posture.

The meet is idempotent, commutative, and associative. Effective bounds
MUST NOT widen host policy. Operational narrowing and acknowledged
protected narrowing MUST emit clamp evidence. `model_policy` and
`data_bindings` are outside the intersection.

### Monetary units

Every `max_cost.amount` uses the millionths scale defined in protocol §2.
Verifiers compare amounts as integers and MUST deny mixed currencies with
`bound_unit_mismatch`; they perform no currency conversion.
Federation `resource_policy.cost` uses the same millionths scale in the
currency of the bound Deployment Manifest's `host_bounds.max_cost`.
This unit definition adds no new federation comparison or host operation.

A widening comparison requires two valid, complete bound sets. A
malformed, incomplete, or incomparable set cannot establish non-widening.

### Lattice ordering and marker placement

The orders below run from first to last. Classification and disclosure
meet at the minimum; authority, approval, and impact obligations meet at
the maximum:

| Family | Order |
|---|---|
| classification | public, internal, confidential, restricted |
| disclosure | none, summary, detail, full |
| authority | none, local_policy, external_authority_required |
| approval | none, human_required, separated_human_required |
| impact | ordinary, money, authority, secret |

Only classification carries `pci` and `phi` markers in the algebra input
`{ordinal,markers}`; their effective set is the union, sorted in projections.
Artifact Blueprint and Deployment classification members remain strings.

Federation result classification is a closed object with `level` (one
classification ordinal) and `markers` (an array of distinct `pci` / `phi`
strings, possibly empty). Markers do not form new
ordinal levels. Corpus references: `bounds_algebra.intersect` widening and
marker cases, and `reconcile-protected-deny` / `reconcile-protected-acknowledge`.

### Predicates and bounded schemas

A predicate is a closed object with `op` and exactly its operands:

| Operators | Operands |
|---|---|
| `and`, `or` | `args`: nonempty predicate array |
| `not` | `args`: exactly one predicate |
| `eq`, `ne`, `lt`, `lte`, `gt`, `gte` | nonempty string-array `path`, JSON `value` |
| `in` | `path`, JSON-array `values` (may be empty) |
| `present`, `absent` | `path` |

The ceiling is 256 nodes, counted depth first on entry, including the root. At entry the
node-ceiling and object/duplicate checks precede operator presence and type, known
operator, unknown member, missing operand, operand shape/cardinality, then path root.
Unknown strings, including JavaScript prototype-property names, deny
`predicate_op_unknown`. Validation requires the first path segment to name a declared
port.

Evaluation resolves later segments as object members or canonical nonnegative decimal array indices (`0` or a nonzero digit followed by digits). Missing paths make
presence false and absence true; value operators deny `predicate_path_unresolved`. Equality and membership compare numbers mathematically and objects without regard to
member order. JSON operands (`path`, `value`, and `values`) and supplied ports MUST be valid bounded JSON values before path resolution. For host-constructed
predicates, the predicate tree follows the predicate node ceiling. Received artifacts still follow the decoder ceilings. Ordering requires two numbers or two strings.
Other pairs deny unresolved. `and` and `or` evaluate operands in order and return the first error even if another operand fixes the boolean result. Corpus references:
every operator on `predicate`, `predicate-exact`, `predicate-overflow`, and `predicate-constructor`.

The bounded JSON Schema 2020-12 dialect permits exactly `$ref`, `$defs`,
`type`, `enum`, `const`, `minimum`, `maximum`, `minLength`, `maxLength`,
`minItems`, `maxItems`, `required`, `properties`, `items`,
`additionalProperties`, and `oneOf`. Boolean schemas are permitted.
References are document-local JSON Pointers. Producers MUST use the RFC 6901
URI fragment spelling. Verifiers percent-decode the fragment as UTF-8 before
splitting on `/` and expanding `~1` and `~0` within each token. Verifiers also
accept the legacy unencoded spelling for spaces. Malformed percent escapes
and invalid UTF-8 deny with `schema_keyword_not_allowed`. Unresolved references
and cycles deny.

The complexity meter is bounded at 512 and counts visited nodes, keywords,
branches, and four times maximum path depth. String lengths count code points.
Keyword evaluation order is the order above with `$defs` excluded from evaluation. Corpus references include the valid, unknown-keyword,
complexity, reference, type and cardinality cases on `schema.validate_instance`.

## 10. Compatibility and binding

A manifest's `blueprint_release` MUST bind to exactly one Blueprint
content digest (digest equality only; no fuzzy match).
`build_identities` carry exact identities; compatibility verification
MUST be identity-exact or deny: a range expression, missing entry, or
duplicate denies (`compatibility_identity_inexact`,
`compatibility_entry_missing`, `compatibility_duplicate_entry`).

Binding verification is a pinned deny-ordered check including
attestation freshness (`binding_attestation_stale`) and
descriptor-digest equality (`binding_descriptor_mismatch`: the tool
rug-pull case). Corpus reference is `reconcile-descriptor-replaced`.

### Revision 2 binding schema

In a revision 2 Deployment, `schema_digest` MUST identify the JCS encoding
of the closed object `{"argument_schema": document, "result_schema": document}`
under the `binding-schema` separator and zero octet (§5). Both schemas MUST
parse under the bounded dialect. Where the Blueprint has a capability with
the same operation name, its signed schemas MUST equal both observed schemas.

Under revision 1, the adapter schema linkage is undefined. Call checks use
the signed Blueprint capability schemas and report `adapter schema linkage
undefined under revision 1`. An effect-only call requires revision 2.
A revision 1 call for that operation MUST deny `binding_incomplete` at
`["call", "operation", "adapter_schema_linkage_undefined_revision_1"]`.

### Call commitments

Hash the exact argument bytes under `agent-blueprint-protocol/call-argument`
to obtain the tagged `argument_digest`. Hash the JCS encoding of the closed
commitment object under `agent-blueprint-protocol/call-input`. Its members
are `blueprint_snapshot_digest`, `deployment_snapshot_digest`, `policy_digest`,
and `call`.

The `call` member contains exactly `id`, `blueprint_digest`,
`deployment_digest`, `operation`, `kind`, `adapter`, `descriptor_digest`,
`schema_digest`, `impact`, `maximum_impact`, `classification`,
`classification_ceiling`, `disclosure_ceiling`, `argument_digest`,
`effect_owner_adapter`, `recovery_interface_digest`, `attempt`, and
`execution_boundary`. Each classification contains `ordinal` and `markers`.
Sort the markers by name. Use null for absent recovery or Procedure
identities. The host supplies the saved commitment when checking the
corresponding returned call. Hash the exact checked result bytes under
`agent-blueprint-protocol/call-result` (§5).

## 11. Federation profile

The logical TaskEnvelope has 23 possible members. Its transport carriers
combine native fields with an extension body under the registered
`io.github.baselabs/federation` profile or its deprecated
`com.example/federation` spelling. No new transport-native field is defined.
The mapping's 3 native, 5 partial, and 15 extension classifications describe
semantic correspondence; the following placement rules define carriage.

| Logical members | A2A Task carrier | MCP Task carrier |
|---|---|---|
| `task_identity`, `recovery_handle` | both reconstructed from `id` | both reconstructed from `taskId` |
| `checkpoint_status` or `terminal_state` | reconstructed from `status.state` through the A2A state codec | reconstructed from `status` through the MCP state codec |
| Every other present envelope member | `metadata["https://baselabs.github.io/agent_blueprint_protocol/extensions/federation"]` body | `_meta["io.github.baselabs/federation"]` body |

The deprecated A2A key is `https://example.com/extensions/federation`; the deprecated MCP
key is `com.example/federation`. A carrier MUST contain exactly one supported federation
key. Both supported keys together, or any of the four native logical member names inside
its extension body, MUST deny `federation_mapping_conflict`. To encode a carrier,
`recovery_handle` MUST equal `task_identity`, and an observed checkpoint or terminal state
MUST be present.

A missing observed state denies `invalid_constraint`; a different recovery handle denies
`federation_mapping_conflict`.

The complete carrier MUST fit the decoder ceilings before projection,
including unrelated metadata. Before envelope verification, the decoder combines the body with the
native identifier twice (as `task_identity` and `recovery_handle`) and the
mapped state. Terminal states populate `terminal_state`; all other mapped
states populate `checkpoint_status`. It then validates the reconstructed
closed envelope, including bounds, portability, and cross-member hooks.

`parent_execution_reference`, `input_commitment`, `time_policy`, and
`checkpoint_request` remain in the body despite their partial native
correspondences. MCP `ttlMs` never supplies `time_policy`. Carrier cases on
`federation.decode` certify carriage-key selection and rejection of native
members in the extension body in both implementations.

State codecs MUST be lossy-aware: A2A `SUBMITTED`/`REJECTED`/`AUTH_REQUIRED` deny crossing
into MCP, `UNSPECIFIED` is unmapped (`federation_state_unmappable`); cancellation MUST
remain a request, never a terminal receipt.

A Terminal Commitment digests task identity, terminal state, result digest, result
classification, compatibility ref, authority-proof refs, and checkpoint-history
commitment; ANY divergence between receipts for one task identity MUST deny
`federation_terminal_conflict`, not just state divergence. Each supplied prior fact MUST
contain a valid task identity, terminal state, and commitment digest. A malformed prior
fact denies with `invalid_type`.

Receipt verification applies the complete envelope grammar and portability checks before verifying the
signature, including for in-memory envelopes. `Federation.verify_commitment` compares issuer/subject/audience
against the receiving context (`audience_mismatch`). A flat key pool establishes signature validity under the
supplied keys, and an issuer pin compares the signed claim. A verified issuer is returned only when a key
from that issuer's scoped pool verified the signature. Discovery signatures are outside the TaskEnvelope
mapping. Correlation grants nothing.

### Terminal Commitment bytes

The commitment input is a JSON object with exactly `task_identity`, `terminal_state`,
`result_digest`, `result_classification_ceiling`, `compatibility_reference`,
`authority_proof_references`, and `checkpoint_history_commitment`. The result and history
digests come from `evidence_receipt`; the other values come from the envelope.

JCS orders the object keys as `authority_proof_references`,
`checkpoint_history_commitment`, `compatibility_reference`,
`result_classification_ceiling`, `result_digest`, `task_identity`, `terminal_state`.

Array-valued components retain their wire order and are encoded as JSON arrays, never
joined strings or sorted sets. The hash preimage is UTF-8
`agent-blueprint-protocol/federation-envelope`, one zero octet, then UTF-8 JCS of that
object. Corpus reference: the terminal-equivocation cases on
`federation.verify_commitment`.

### Mapping content identity

The mapping identity is the tagged SHA-256 digest of the RFC 8785 canonical JSON array of
the 23 federation mapping rows in ascending `index` order. Each row has exactly five
members. `index` is an integer from 1 to 23. `logical_field`, `a2a_location`,
`mcp_location`, and `verdict` are strings. The location strings are the mapping table's
literal values, including citations and punctuation.

The verdict is `native`, `partial`, or `extension`. The hash preimage starts with the
canonical array's opening bracket and ends with its closing bracket. The mapping rows for
this profile produce `sha-256:4MYCdBdV__u-TTsGPJ5QdpHq_irb4PxhHRBdm64jjPg`.

A producer MAY put that tagged digest in the `identity` of an existing
`compatibility_reference` entry under a producer-selected name.
A receiver MAY supply a mapping identity pin to commitment verification.
After signature, binding, terminal commitment, and issuer, subject, and
audience comparisons succeed, the verifier MUST check that at least one
signed compatibility entry has an `identity` string equal to the pin.

If no entry matches, it MUST deny with `compatibility_entry_missing`
and subject `["compatibility_reference"]`. An omitted or null pin skips
this comparison. Receipt conflict and freshness checks follow it.
The match establishes only a signed reference to mapping content.

### Member grammar: Federation TaskEnvelope (23 members)

The reconstructed envelope is a closed world: one member per logical field. The carrier
placement above supplies its native members and extension body before this grammar is
applied. Cardinality `1` members are required; `0..1` members are optional (absent; there
is no null form). The machine-readable grammar ships as the CDDL artifact under
`spec/grammar/` with the derived JSON Schema beside it.

Cross- member hooks: `checkpoint_status` MUST NOT coexist with `terminal_state`
(`invalid_constraint`), and the terminal hooks bind `terminal_state`/`evidence_receipt`
presence together. The receipt's `terminal_commitment` is the domain-separated digest of
the seven Terminal-Commitment components.

| Member | Card. | Wire form |
|---|---|---|
| `task_identity` | 1 | identifier string |
| `idempotency_identity` | 1 | identifier string |
| `parent_execution_reference` | 0..1 | identifier string |
| `initiating_subject` | 0..1 | identifier string |
| `blueprint_digest` | 1 | tagged digest |
| `deployment_digest` | 1 | tagged digest |
| `input_commitment` | 1 | tagged digest |
| `result_schema` | 1 | tagged digest (result schema identity) |
| `result_classification_ceiling` | 1 | object{ level:classification enum; markers:array of distinct pci/phi strings } |
| `time_policy` | 1 | object{ elapsed_ms: positive integer } |
| `resource_policy` | 1 | object{ attempts, concurrency, tokens, cost: positive integers } |
| `recovery_handle` | 1 | identifier string |
| `issuer` | 1 | identifier string |
| `subject` | 1 | identifier string |
| `audience` | 1 | identifier string |
| `identity_mapping_evidence` | 1 | identity-evidence object (correlation only) |
| `checkpoint_request` | 0..1 | object{ kind: checkpoint enum; request_digest: tagged digest } |
| `checkpoint_status` | 0..1 | checkpoint-status enum |
| `checkpoint_commitment` | 0..1 | tagged digest |
| `terminal_state` | 0..1 | terminal-state enum |
| `evidence_receipt` | 0..1 | object{ result_digest: tagged; checkpoint_history_commitment: tagged; terminal_commitment: tagged; signature: detached JWS envelope } |
| `compatibility_reference` | 1 | array (min 1, unique by name) of object{ name: identifier; identity: nonempty string }. Both fields receive the strict value portability scan. |
| `authority_proof_references` | 1 | array of tagged digests |

## 12. Error vocabulary

A denial has a closed `code` and a `subject` member path. The ceiling
family names one of the eight decoder limits as `ceiling:<key>`. Subjects
contain schema-defined member names and array indices where known, never
unknown names or input values; an unavailable path is an empty array.
Denials carry no input values or free-text detail. An implementation
MUST use the declared codes, and each declared code MUST be reachable.

The 74 codes of this release, with semantics (when the code is
raised, the subject it names, and the host action it demands):

| Code | Raised when | Subject | Host action |
|---|---|---|---|
| `attestation_malformed` | an artifact supplies a nonempty attestations array in revision 1 | attestations | omit the member or use an empty array |
| `audience_mismatch` | a federation receipt's issuer/subject/audience does not match the receiving context | federation envelope | reject the receipt |
| `base64url_invalid` | an unpadded base64url lexeme has a non-alphabet character or is not a canonical encoding, including one alphabet character on its own | offending member | reject the artifact |
| `base64url_padded` | a base64url value arrives padded | offending member | reject the artifact |
| `binding_attestation_stale` | a tool-binding timestamp is later than the host clock or older than the supplied freshness window | tool_bindings | reject the import as stale |
| `binding_descriptor_mismatch` | a bound tool's descriptor digest differs from the observed descriptor | tool_bindings | halt the binding (rug-pull guard) |
| `binding_incomplete` | the binding check set is incomplete where completeness is required | bind surface | halt the import (reconcile denies) |
| `bound_source_missing` | an intersection input names a bound source that is absent | bounds sources | reject the intersection call |
| `bound_unit_mismatch` | two bounds meet with incompatible units | bounds | reject the intersection call |
| `bound_unknown` | a bounds-algebra BoundSet names a member outside its closed 13-name vocabulary | bounds set | reject the artifact |
| `bound_value_invalid` | a bound value fails its shape or range check | bounds | reject the artifact |
| `compatibility_duplicate_entry` | build_identities carries a duplicate identity, or two observations match the same declared build | build_identities | deny compatibility |
| `compatibility_entry_missing` | verification requires an identity with no matching entry | build_identities or compatibility_reference | deny compatibility |
| `compatibility_identity_inexact` | a build identity is a range or fuzzy form | build_identities | reject the manifest |
| `corpus_applicability_incomplete` | the corpus applicability floor has uncovered cells | corpus index | operator: fix the corpus; never a wire condition |
| `corpus_case_id_duplicate` | two corpus cases share an id | corpus | operator: fix the corpus |
| `corpus_case_invalid` | a corpus case fails its own schema | corpus | operator: fix the corpus |
| `corpus_count_mismatch` | the index case total disagrees with the case set | corpus index | operator: regenerate the index |
| `corpus_empty` | the corpus carries no cases | corpus | operator: fix the corpus |
| `corpus_file_set_mismatch` | the corpus file set differs from the index (both directions) | corpus | operator: fix the corpus |
| `corpus_hash_mismatch` | a corpus file's hash differs from the index entry | corpus | operator: fix the corpus |
| `corpus_index_invalid` | the corpus index fails its structural parse | corpus index | operator: regenerate the index |
| `deployment_digest_mismatch` | binding compares deployment.blueprint_release.content_digest to the supplied Blueprint and they differ; it does not name the Deployment's own content-digest check | blueprint_release.content_digest | reject the manifest (tamper) |
| `digest_algorithm_unsupported` | an unknown digest algorithm tag | digest member | reject the artifact |
| `digest_encoding_invalid` | a malformed digest body | digest member | reject the artifact |
| `digest_mismatch` | a declared Blueprint or Deployment content digest differs from its covered bytes, signed attributes name a different artifact digest, or a federation receipt digest/commitment differs from its recomputation | known digest member | reject the artifact (tamper) |
| `duplicate_member` | a duplicate JSON member name (I-JSON) | bytes | reject the artifact |
| `extension_criticality_conflict` | declared criticality conflicts with the registry | extensions | reject the artifact |
| `extension_duplicate` | one namespace appears twice in extensions | extensions | reject the artifact |
| `extension_namespace_invalid` | a namespace fails the reverse-DNS-plus-path form | extensions | reject the artifact |
| `extension_payload_forbidden` | a payload appears where the registry forbids one | extensions | reject the artifact |
| `extension_retired` | a retired namespace is declared critical | extensions | reject the artifact |
| `extension_schema_digest_mismatch` | the digest of a host-supplied critical-extension schema differs from the registered schema pin; this is not an artifact-body digest comparison | extensions | reject the artifact |
| `extension_schema_unavailable` | no host schema is supplied for a digest-pinned critical body | extensions | reject the artifact |
| `extension_unknown_critical` | an unregistered or reserved namespace is declared critical | extensions | reject the artifact |
| `federation_mapping_conflict` | carrier field placement or native identities conflict | federation codec | reject the crossing |
| `federation_state_unmappable` | a state is unmappable (e.g. A2A UNSPECIFIED) | federation codec | reject the crossing |
| `federation_terminal_conflict` | two receipts for one task identity diverge in any commitment component | federation envelope | reject the later receipt |
| `forbidden_portable_value` | a value shape trips the portability denylist | offending member | reject the artifact |
| `integer_magnitude` | canonical encoding receives a tagged integer outside ±(2^53−1), including a hand-built value; this is not the JSON lexeme rule | integer value | reject the artifact |
| `invalid_cardinality` | an array violates min/max items | offending member | reject the artifact |
| `invalid_constraint` | a member fails a value constraint, signer key_ids repeat, or a federation receipt's signed created_at falls outside its explicit inclusive receiving-context pins | offending member | reject the artifact |
| `invalid_encoding` | a member fails its encoding form | offending member | reject the artifact |
| `invalid_number` | a number lexeme is malformed | bytes | reject the artifact |
| `invalid_syntax` | the JSON text is syntactically invalid | bytes | reject the artifact |
| `invalid_type` | a JSON tag disagrees with a field or instance schema (a float-tagged integral value still fails an integer field), a hand-built tagged value is malformed, or a host API argument has the wrong shape | known member or API argument | reject the artifact |
| `lifecycle_state_invalid` | a deployment lifecycle state is unknown | lifecycle | reject the manifest |
| `missing_ceiling` | an operational bound is absent (never infinity) | ceilings | reject the artifact |
| `missing_required_field` | a required member is absent | the member | reject the artifact |
| `no_authoritative_recovery` | a mutation-kind operation is bound while the effect owner's recovery is none | effect_owner | reject the import |
| `non_canonical_bytes` | interchange bytes are not already canonical | bytes | reject before any semantic read |
| `nonportable_content` | an authority-shaped claim rides portable content | offending member | reject the artifact |
| `number_not_double_expressible` | JSON decoding receives a pure-digit integer lexeme outside ±(2^53−1) whose conversion to a double and canonical serialization does not reproduce that lexeme exactly | number input | reject the artifact |
| `predicate_nodes_exceeded` | a predicate AST exceeds the node ceiling | predicate | reject the artifact |
| `predicate_op_unknown` | a predicate names an unknown operator | predicate | reject the artifact |
| `predicate_path_unresolved` | a predicate path resolves against no declared port | predicate | reject the artifact |
| `protected_bound_clamp_denied` | a protected bound narrows without the acknowledge opt-in | bounds | reject, or opt in and record evidence |
| `protocol_revision_unsupported` | the revision is outside the declared set (both directions) | protocol_revision | reject the artifact |
| `required_core_field_not_digest_covered` | a required core field names an evidence-only member | required_core_fields | reject the artifact |
| `required_core_field_unsupported` | a required core field is unknown or absent from the consumer's supported field set | required_core_fields | reject the artifact |
| `schema_complexity_exceeded` | a schema exceeds the complexity meter | schema document | reject the artifact |
| `schema_dialect_unknown` | a schema names an unknown dialect | schema document | reject the artifact |
| `schema_invalid_shape` | a schema is structurally malformed | schema document | reject the artifact |
| `schema_keyword_not_allowed` | a schema uses a keyword outside the bounded dialect | schema document | reject the artifact |
| `schema_keyword_value_invalid` | a schema keyword carries an invalid value | schema document | reject the artifact |
| `schema_ref_cycle` | a schema $ref cycle | schema document | reject the artifact |
| `schema_ref_unresolvable` | a schema $ref resolves nowhere | schema document | reject the artifact |
| `signature_algorithm_unsupported` | header alg is neither EdDSA nor Ed25519, signed_attributes.algorithm is not Ed25519, or no matching key is usable Ed25519 (wrong algorithm/length, non-canonical, off-curve, or small-order) | signatures | halt the import (reconcile denies) |
| `signature_key_unsupported` | no supplied key matches the `key_id` | signatures | halt the import (reconcile denies) |
| `signature_malformed` | a signature envelope fails its parse | signatures | halt the import (reconcile denies) |
| `signature_not_verified` | the cryptographic verification fails, or R or S breaks the strict encoding rule (§6) | signatures | halt the import (reconcile denies) |
| `trailing_bytes` | bytes follow the JSON value | bytes | reject the artifact |
| `unknown_bound` | a decoder-limit override names no field of Bounds (distinct from the algebra bound set) | decoder limits | reject the artifact |
| `unknown_member` | a member is outside the closed world | its known parent path, or `[]` at the root | reject the artifact |
The parameterized family `ceiling:<key>` covers the eight decoder
limit names. Error codes describe protocol denials.

Non-error notices are outcomes outside the error vocabulary. A retained
optional retired namespace uses the same `extension_retired` spelling as the critical denial.

| Notice | Meaning |
|---|---|
| `extension_deprecated` | a supported namespace is deprecated |
| `extension_retired` | an optional namespace is retired and its content is retained |
| `extension_unknown_optional_retained` | optional content is retained without interpreting it |
| `clamp_applied` | bounds narrowed with structured clamp evidence |

Conformance runners preserve present input types rather than coercing wrong
types to defaults: malformed binding objects and malformed nested support
collections deny `invalid_type` before the operation, JSON null remains a
schema instance, bound sources are constructed in blueprint/deployment/host
order before totality is checked, and omitted or null bounds, support, receiving context,
or receiving identity pins retain their existing absent-input meaning.

## 13. Evidence and reconcile

The earlier `reconcile(blueprint, deployment, inputs)` call runs
canonical, digest, negotiation, structure, portability, signatures, bind
and bounds, in that order. Its result is an evidence record of per-surface checks,
effective bounds, clamp evidence, and `not_verified`, which MUST be non-empty BY CONSTRUCTION, always naming at least the
seven host-owned surfaces this protocol structurally cannot establish: `tenancy`, `live_policy`, `authority`,
`effect_ownership`, `execution`, `billing`, `evaluation_truth`. A caller SHOULD NOT read an Evidence record and conclude
"everything is fine": the record itself names what it did not check.

A check MAY state `verified: true` only after at least one verification
ran and passed. Zero signatures yields `verified: false` with typed detail
`no_signatures_present`; reconcile still succeeds. A signature check that
passes carries a typed signatures detail naming distinct verifying key_ids.
No free-text detail strings are emitted. Retained or quarantined optional
extension payloads are not reported as verified payloads.

The binding detail lists completed and skipped checks. Completeness
requires a binding for every declared operation. Effect recovery requires
coverage of every declared mutation. A bind check is false when either
coverage is incomplete, any binding lacks a matching descriptor observation,
or freshness is unchecked. Freshness requires both `now` and a maximum
attestation age. A future-date check alone does not establish staleness
verification. An invalid supplied clock MUST deny with `invalid_type`.

Clock comparison preserves the four-digit year. Text binding observations
may use a known numeric offset with hours 00 to 23 and minutes 00 to 59.
Those skipped surfaces and every false check surface join `not_verified`.
Canonical checks on structs establish encodability. Equality to received
bytes requires those bytes.

The cases `reconcile-descriptors-absent`, `reconcile-descriptors-partial`,
and `reconcile-descriptor-other-operation` exercise descriptor coverage.
`signature_created_at`, `lifecycle_state`, and `signature_time_validity` MUST
appear in `not_verified`, in that order after the other host-owned facts.
Permissive reconciliation format-checks the signed signature timestamp
and shape-checks lifecycle state. It leaves the validity periods of the
signing key and the signature to the host.

Federation receipt verification separately supports the existing explicit
`created_after` and `created_before` receiving-context pins. Both are
optional, valid RFC 3339 Z-form whole seconds, inclusive, and compare the
signed `created_at`. The check runs after receipt-conflict detection;
malformed pins deny `invalid_type`, and a receipt outside a supplied pin
denies `invalid_constraint`.

### Strict import

Authorization stays separate.

Check exact received bytes or encode a draft under the supplied parser
limits. A checked artifact retains the bytes, parser profile and byte source.
The artifact-snapshot digest hashes the exact canonical bytes, including
signatures and attestations. Encoded drafts establish encodability and leave
received-byte equality as an acknowledged omission if the host permits it.

The host supplies a stable import policy and distinct inputs for the current
clock, lifecycle, observations, Procedure context and acknowledgments. Host
time and maximum ages use integer milliseconds. Signed artifact timestamps
use the protocol's whole-second profile. Each
artifact has an independent signer scope and a nonempty set of required
fingerprints. The Blueprint's pinned signer scope equals its producer identity.
The Deployment signer scope comes from a separate host pin. A fingerprint
hashes the label `Ed25519`, a zero octet and the exact 32 raw public-key bytes
under the signer-fingerprint separator (§5). Every carried signature must
verify over the recomputed digest for the artifact and expected purpose.
All required distinct fingerprints must be present.

A release rule requires a minimum release number or an exact pin. Both rules
identify the publisher and Blueprint id. The exact pin also requires the
content digest. A current lifecycle snapshot identifies the active artifacts
and keys. Check its maximum age and validity, the Deployment activation
time, and each signing key's validity at signed creation and at the supplied
clock. Reject future signatures and signatures older than the policy's
maximum signature age. Maximum age and validity comparisons include their
endpoints.

Strict negotiation requires support and presence for the consumed core fields
and for the host- and producer-required fields. Check each supported
eligibility kind and critical extension against its pinned schema and semantic
rule. The host selects the rule before inspecting the artifact. Returning
the rule identity is the verifier's mitigation for an uninformative host
predicate. Extension facts carry
side, namespace, lifecycle, schema comparison, disposition and notices.
A Procedure inventory identifies its manifest and binds the attempt, execution
boundary and phase. Compare all three context fields to the host expectation.
The procedure-inventory digest identifies the exact inventory as an output.
When the host supplies a Procedure predicate, also evaluate it and report
its rule identity alongside the inventory facts.

Binding returns the exact linked Blueprint release and the operations and
identities compared. Every host-required operation must have a binding.
Timestamped observations identify the Deployment digest, operation and adapter.
Check the signed attestation age and observation age independently. Compare
installed builds solely with the Deployment's own exact build identities.
Each bound mutation needs a fresh observed recovery interface and its
Deployment-pinned build of kind `adapter`. Check the build identity and the
`effect_owner.adapter_identity` independently and report both comparisons.
The authoritative declaration alone supplies no recovery observation.

An omitted required check denies. A host may permit a specific omission.
The supplied acknowledgments must equal the actual omissions by check,
subject and reason. Policy and input identities hash closed canonical
records separately. The input identity covers the policy identity, both
artifact snapshot identities and profiles, supplied observations and
acknowledgments. Verifiers accept a checked import with the independently
held scope the host retained from its own import. Results describe the
comparisons executed and the omissions acknowledged. A caller-authored or
serialized evidence value alone establishes no checked-import provenance.

Encode the policy and the normalized host inputs separately. Each encoding
uses the JSON profile limits (§3), including 5,000,000 bytes and 200,000
nodes. The total is at most 32,000,000 bytes across the two artifact
snapshots, the policy and host input encodings, the supplied Procedure
child bytes, and the canonical Procedure documents.

Within strict import, validate policy and host input shape, checked artifacts
and signatures, lifecycle and release, negotiation and Procedure, binding
and observations, then bounds and maximum impact. Compare actual omissions
to acknowledgments after checking present observations. Compare the
Blueprint before the Deployment where both are subjects of the same stage.

### Call checks

For one call from the checked operation set, supply the artifact, adapter,
descriptor and schema identities, current clock and lifecycle snapshot.
Refuse clock or snapshot regression, stale observations and changed
identities. Check argument and result bytes against the applicable schemas.
Intersect the per-call impact maximum with the imported rule. Combine the
validated actual call impact with the other sources of impact obligations
using the strictest value. Return the applicable classification, disclosure,
approval, authority and recovery obligations for the operation. For a returned call, match the commitment the
host stored before sending. The commitment binds the call identity, artifact
snapshots, policy, `argument_digest` and the applicable Procedure context
(§10).

The structural check compares host-supplied current usage and a proposed
step to the imported attempts, concurrency, fan-out, descendants, depth and
elapsed time limits. Direct children cannot exceed descendants. The host
supplies and stores usage.

In revision 2, `model_policy` limits apply to one call. The verifier keeps no
count or sum across calls. The per-call check compares the selected model
role and declared token and cost maxima in their declared units. An
incomparable currency denies.

## 14. Portability

Portable artifacts MUST NOT contain secrets, private keys, live grants, tenant
identifiers, raw endpoints, database primary keys, or backend engine identifiers, enforced
structurally (member-name and value-shape denylists over the open regions, at any depth,
name-spelling-normalized) and red-cased per class in the corpus.

A portability pass is not sufficiency; the guard is necessary, not sufficient: opaque
quarantined extension bodies are typed as unscanned, and portability claims attach only to
schema-validated content. Concrete provider/model names, credentials, engine ids, and
endpoints resolve host-side and are unrepresentable in self-fulfilling artifacts.

## 15. Conformance

The package ships a portable conformance corpus (`priv/conformance/`): 766 cases covering
every required cell of the 19-surface × 31-class applicability floor, full-registry golden
artifacts, RFC 8785 number vectors, and deterministic Ed25519 fixtures, at corpus digest
`sha-256:LxVnsFSYzoU5CIXSYjMmLWusyYiNuU87h_zQZEUY7x4`. Corpus identity is the digest of
the domain-separated index, versioned by digest, not by name.

The loader is pure over an in-memory path-to-bytes map and verifies per-file hashes, exact
file set (both directions), counts, id-uniqueness, and applicability totality; the report
refuses a vacuous green. Each shipped CLI states on stderr whether the loaded corpus
digest equals the release-certified corpus digest in the release metadata. Other corpora,
including prior-release corpora, may run; their agreement does not establish a pass on the
release-certified corpus. This label is separate from the canonical stdout report.

A repo-side second-language verifier (`verifier/`, TypeScript on Node ≥ 24, `node:`
builtins only, never in the Hex archive) independently recomputes every corpus verdict and
integrity check with its own scanner, canonicalizer, and `node:crypto` Ed25519 path; the
release gate requires its report to be byte-identical to the Elixir escript's over both
the repo corpus and the built archive's corpus.

Mutation gates break the implementation at pinned points, including each reconcile stage
and its order, and require the corpus to go red on each; a vacuous case set is a build
failure.

A `signature.verify` case whose signature decodes to 64 bytes also pins
`expected.strict_signature`, the strict signature rule's verdict on those bytes (§6), and
an implementation agrees with the case only when its own rule gives the same verdict, so
the corpus sees each clause of the rule even where a cryptographic backend already rejects
the same bytes.

### Conforming implementations (normative)

The verifier class covers every applicable cell of the corpus. An
implementation conforms at a release only when its complete results
document for the release-certified corpus is byte-identical to the
certified results document at `spec/conformance/certified-results.json` shipped
with that release. The [runner contract](conformance/runner.md) specifies
the case format, dispatch, projections, integrity checks, and summary.

The [execution protocol](conformance/execution.md) lets an external harness
drive and judge an implementation without supplying expected answers.
Skipping cases or applicable surfaces is not conformance. The aggregate
report is a summary and is insufficient to establish per-case agreement.

An unsigned claim separately identifies implementation, source, platform,
and the exact corpus, registry, and results-document digests. A corpus
pass does not prove honest computation, anything outside that census,
or any host behavior. No producer conformance class is defined: producer
round trips and wire validity are covered by verifier cases, not a
separate claim of producer behavior.

## 16. The shipped surface (informative: the reference implementation)

The reference implementation exposes decoding, negotiation, comparison,
bounds intersection, signature verification and reconciliation as library
operations. The CLI reports conformance separately from import evidence.

### The blueprint card (informative: a derived projection)

A "blueprint card" is a DERIVED, non-normative projection of a Blueprint for discovery and
display contexts: a small member set (typically the identity, producer, classification
ceiling, a capability summary, and the content digest) extracted from VERIFIED artifact
bytes. Three rules govern it.

The full artifact remains the only source of truth; a card asserts nothing the artifact
does not, and carries the content digest precisely so any reader can bind the summary back
to the exact verified bytes. A card is never a conforming implementation surface: partial
conformance is not conformance (the conformance clause), and nothing in this protocol
verifies a card as a standalone artifact.

Consumers either re-derive a card from bytes they verified themselves or treat one they
received as unverified display data, the same posture as any other pre-verification
summary.

### The release-identity manifest (informative: the reference implementation)

The reference implementation ships `priv/release-metadata.json` (mirrored byte-identically
inside its npm kit) as the machine-readable release identity. It is a versioned public
contract of the REFERENCE IMPLEMENTATION, not a conformance requirement: a third-party
conformer publishes its own identity statement satisfying the conformance clause (§15).

Within a `manifest_version`, evolution is additive-only: fields are added, never removed,
retyped, or resemanticized; a breaking shape change bumps `manifest_version` and is itself
a release.

The fields at manifest version 2: the format tag, the manifest version, the package name and version, the `verification_semantics_version` (§7's axis), the `digest_identity` label naming
the closed digest scheme (RFC 8785 JCS canonical bytes; SHA-256; domain-separated preimages; tagged unpadded base64url, unchanged across every release to date), the wire
`protocol_revisions_supported`, `prior_census_verdicts` (the certified compatibility matrix: per prior census digest, `equivalent`: per-case verdict agreement, certified by replay; or
`diverged_by_registry_census`: divergences explained by registry differences; or `not_equivalent`, an authored semantics-break claim), the specification, corpus, and registry digests,
the corpus index hash, the verifier runtime floor, the verifier-kit identity (name, registry, version), and the archive-authorization stance. The companion `priv/release-history.json`
carries one append-only row per manifest-era release: the retroactive mapping a consumer binds when upgrading between pins.

### Installed package contents identity (normative for the reference releases)

For every reference release whose specification includes this section, the published
`release-manifest.json` MUST contain the release metadata and a `package_checksums` object
with one tagged SHA-256 digest each under `hex` and `npm`. Each checksum MUST be derived
from the corresponding published archive. The Hex file set is the payload of
`contents.tar.gz`. The npm file set is the payload below the tarball's `package/`
directory.

Archive headers, file metadata and directory entries are outside the checksum.

The preimage starts with the UTF-8 bytes of `agent-blueprint-protocol/package-contents`, a
zero byte, the ASCII distribution name (`hex` or `npm`), and a zero byte. Append the same
file frames used for the specification digest. Each frame is the path byte length as an
unsigned 64-bit big-endian integer, the UTF-8 path, the file byte length in the same
integer encoding, and the exact file bytes.

Paths are relative to the installation root, use `/` separators without a leading slash,
and sort lexicographically by unsigned UTF-8 bytes. Path components MUST be valid UTF-8
without backslashes. The result is `sha-256:` followed by unpadded base64url.

The checksum MUST omit `priv/release-metadata.json` and
`priv/release-history.json` for Hex, and `dist/release-metadata.json`
and `dist/release-history.json` for npm. From an installed Hex root,
also omit the installer records `.hex` and `hex_metadata.config`.

All other regular files, including dotfiles, MUST participate. An
unreadable tree or a non-directory entry other than a regular file
MUST fail verification. The verification result MUST report
`digest_mismatch` when the computed and published digests differ.

Consumers MUST use the checksum from a trusted copy of the manifest
for the intended release and distribution. The check establishes
covered file identity. Historical compatibility replay evaluates
verification semantics and does not compare package checksums.

## 17. Security considerations (normative)

The table names protocol threats, their conformance case classes, and
the corresponding mitigations.

| Threat | Vector | Corpus class | Mitigation |
|---|---|---|---|
| Artifact tamper | bytes edited after signing | `tamper_meaningful_byte` `digest_mismatch` | content digests over exact received bytes; `digest_mismatch` denies (checked after structure and portability in standalone decode; checked before negotiation and structure in reconcile, always before signatures and binding) |
| Canonicality laundering | non-canonical spellings of the same value | `invalid_duplicate` | MUST-already-be-canonical interchange bytes; `non_canonical_bytes` |
| Signature substitution | a signature lifted onto another artifact/purpose | `signature_invalid` | purpose-pinned signed attributes; digest covers revision + identity members |
| Protocol downgrade | an older/newer revision forced on a consumer | `revision_above_max` `revision_below_min` | explicit revision SETs, both directions deny `protocol_revision_unsupported` |
| Extension rug-pull via registry | unknown/retired namespace forced critical | `extension_unknown_critical` | registry-state table; deny with typed codes |
| Schema-pin evasion | critical body validated against a different schema | `extension_schema_unavailable` | digest-pinned schemas; `extension_schema_digest_mismatch` |
| Tool rug-pull | a bound tool's descriptor replaced out-of-band | `binding_stale` `compatibility_range_rejected` | binding verification: descriptor-digest equality + attestation freshness + identity-exact entries |
| Ceiling widening | a bound or ceiling raised after the fact | `bound_widening_operational` `bound_widening_protected` | bounds may narrow only; protected narrowing denies by default; effective bounds never widen host policy |
| Quarantined-content laundering | unscanned payload smuggled into a claim | `extension_unknown_optional_roundtrip` `forbidden_portable_value` | quarantine is typed unscanned; portability claims attach only to schema-validated content |
| Receipt equivocation | two diverging terminal receipts for one task | `terminal_equivocation` `federation_terminal_conflict` | Terminal Commitment over seven components; ANY divergence denies |
| Misaddressed execution | a receipt verified by the wrong receiver | `audience_mismatch` | issuer/subject/audience checked against the receiving context |
| Required-field laundering | an evidence-only member promoted to a requirement | `required_field_not_covered` | required core fields MUST be digest-covered |

The non-authorizing boundary is itself a security property: every
verification result is evidence, the `not_verified` set is non-empty by
construction naming the host-owned surfaces, and no code path grants
authority. Small-order Ed25519 keys reject; the package performs no key
discovery or trust selection; a wrong key is a typed denial, never a
silent pass.

## 18. Privacy considerations (normative)

The portability guard is the protocol's data-minimization profile, stated as a normative
constraint set: portable artifacts MUST NOT carry secrets, private keys, live grants,
tenant identifiers, raw endpoints, database primary keys, or backend engine identifiers,
enforced structurally at any depth (member-name and value-shape denylists,
name-spelling-normalized) and exercised per class by the corpus
(`forbidden_portable_value`).

The honest limits are part of the contract: identifier-shaped values with the UUID grammar
are exempt by shape, so the guard is structural, not semantic; a tenant identifier encoded
as a UUID is not caught by the value-shape arm; quarantined extension bodies are typed as
unscanned (`extension_unknown_optional_roundtrip` carries the round-trip obligation), and
portability claims attach only to schema-validated content; a producer MUST NOT present a
portability pass as a privacy guarantee.

Federation identity members (`issuer`, `subject`, `audience`, `identity_mapping_evidence`)
are correlation material only: an authority-shaped claim in the evidence block denies
`nonportable_content`, and possession of a key is never an identity claim.

## 19. Positioning: protocol neighbors (informative)

AI Catalog and Agentic Resource Discovery address discovery. A2A defines
task exchange, and MCP defines access to tools and data. A discovery entry
can reference a Blueprint digest. The Federation TaskEnvelope carries
Blueprint and Manifest digest references across native task fields and
extension metadata.

AI Catalog hashes retrieved bytes for URL artifacts and JCS bytes for inline
data. Agent Blueprint Protocol content digests use domain separation.
Both use detached JWS over JCS. Catalog requires a protected `typ` marker
and forbids the protected `b64` header. Agent Blueprint Protocol signatures
use `b64=false`. Each format has its own signature verification inputs.

SCITT is IETF work on transparent supply-chain statements; ABP detects
receipt divergence only against locally held prior receipts and is not a
transparency service. OASF is an open schema framework for
agent metadata; ABP's artifact and evidence contracts have a different scope.

WIMSE is IETF work on workload identity across systems; ABP accepts supplied
keys and never establishes a workload identity. AuthZEN is OpenID Foundation
work on authorization interoperability; ABP produces non-authorizing evidence.

AP2 is an open agent payments protocol; ABP's money bound is a magnitude constraint and
carries no payment authority. The IETF agentproto working group, chartered under
`charter-ietf-agentproto-01` (approved October 8, 2026), works on dialog management for
agent interactions, with `draft-ietf-agentproto-usecases-requirements-00` (November 20,
2026) as its first adopted document. ABP defines a portable contract and evidence layer
that is independent of dialog management.

These are positioning statements, not mappings or conformance claims about those projects.

## 20. Registry considerations

Revision 1 fixes the `sha-256` digest tag, `EdDSA` and `Ed25519`
identifiers for one signature algorithm, the three signed purposes, digest
domains, and artifact member sets. Registry operations follow
[the operations process](registry/OPERATIONS.md).

### Evolution within a major version

The namespace deprecation and non-retirement guarantee applies to registered
entries shipped by the release. Hosts manage the lifecycle of their own entries.

A minor release MAY add the following opt-in capabilities. It MUST NOT
change existing bytes, defaults, required inputs, or documented return
contracts of existing calls:

- Protocol revisions, each with its own member and algorithm sets. A verifier
  MUST keep accepting every earlier supported revision throughout the major.
  A new signature algorithm MUST enter through a new protocol revision.
- Registered namespaces and federation profiles. An incompatible federation
  envelope MUST use a new registered critical namespace beside the existing
  profiles; existing shipped profiles MUST NOT retire during the major. The current
  envelope and commitment preimage remain unchanged.
- Conformance surfaces and corpus cases. Each new corpus is a new census;
  claims against an earlier corpus digest remain valid for that digest.
- CLI modes and flags, explicitly selected execution-protocol versions, notices,
  evidence check kinds and detail variants, and additional runtime support.
  Harnesses and adapters MUST continue to support execution version 1 for
  the whole major; a successor MUST be selected explicitly.

Within the major, the error-code set and each code's meaning MUST remain
unchanged. `ErrorCode` is closed for all of 1.x. A new mechanism MUST reuse
an existing code whose meaning fits; otherwise it waits for the next major.

Inputs certified under a released census MUST keep their verdicts at the same
verification-semantics version. A security correction or registry change that moves a
verdict MUST increment that version and declare it in the release history, recording
prior-census equivalence or divergence as specified in section 7. Artifact member sets and
signed-byte formats for existing revisions, and the format of every released results
document, claim, and corpus, MUST remain unchanged.

New inputs under a new revision do not reinterpret earlier revisions.

The reference distributions retain Node 24, Elixir 1.19, OTP majors 27,
28, and 29, and TypeScript 5.0.2 as their runtime and compiler floors
throughout 1.x. Added Node, OTP, and Elixir versions expand support; they
never raise those floors. The contributor OTP gate is separate from the
shipped library requirements.

Consumer compatibility follows the declared open and closed surfaces: error codes support
exhaustive handling; notices, evidence surfaces, check kinds, detail variants, and
returned signature algorithm and purpose names are open. Consumers look up known names and
retain a default branch; an unknown entry establishes no familiar fact. Elixir struct
matches select only fields used. Release-manifest readers ignore unknown additive members
but never an unknown equivalence claim.

Any unknown nonzero harness exit is failure. These rules add no host authorization or
execution requirement.

## 21. References

### Normative references

- [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119.html), Key words for use in RFCs to Indicate Requirement Levels (March 1997).
- [RFC 8174](https://www.rfc-editor.org/rfc/rfc8174.html), Ambiguity of Uppercase vs Lowercase in RFC 2119 Key Words (May 2017).
- [RFC 8259](https://www.rfc-editor.org/rfc/rfc8259.html), The JavaScript Object Notation Data Interchange Format (December 2017).
- [RFC 7493](https://www.rfc-editor.org/rfc/rfc7493.html), The I-JSON Message Format (March 2015).
- [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785.html), JSON Canonicalization Scheme (June 2020).
- [RFC 7515](https://www.rfc-editor.org/rfc/rfc7515.html), JSON Web Signature (May 2015).
- [RFC 7797](https://www.rfc-editor.org/rfc/rfc7797.html), JSON Web Signature Unencoded Payload Option (February 2016).
- [RFC 8032](https://www.rfc-editor.org/rfc/rfc8032.html), Edwards-Curve Digital Signature Algorithm (January 2017).
- [RFC 8037](https://www.rfc-editor.org/rfc/rfc8037.html), CFRG Elliptic Curve Diffie-Hellman and Signatures in JOSE (January 2017).
- [RFC 9864](https://www.rfc-editor.org/rfc/rfc9864.html), Fully-Specified Algorithms for JOSE and COSE (October 2025).
- [RFC 3339](https://www.rfc-editor.org/rfc/rfc3339.html), Date and Time on the Internet: Timestamps (July 2002).
- [RFC 8610](https://www.rfc-editor.org/rfc/rfc8610.html), Concise Data Definition Language (June 2019).
- [RFC 9682](https://www.rfc-editor.org/rfc/rfc9682.html), Updates to the Concise Data Definition Language (November 2024).
- [JSON Schema Core, draft 2020-12](https://json-schema.org/draft/2020-12/json-schema-core) and [Validation, draft 2020-12](https://json-schema.org/draft/2020-12/json-schema-validation); only the subset (protocol §9) applies.
- [ECMA-262, sixth edition, June 2015](https://262.ecma-international.org/6.0/#sec-tostring-applied-to-the-number-type), number serialization (ECMA-262 §7.1.12.1) and its Note 2.
- [A2A v1.0.1](https://github.com/a2aproject/A2A/releases/tag/v1.0.1), released May 2026, the federation mapping's released transport baseline.
- [MCP revision 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28) and [Tasks extension v0.2.3, dated specification](https://github.com/modelcontextprotocol/ext-tasks/blob/v0.2.3/specification/2026-07-28/tasks.md). The upstream Tasks contract remains draft-tracking while the extension is Beta; ABP's shipped mapping remains supported throughout 1.x under the stability policy (§20).

### Informative references

- [A2A v1.1.0-rc](https://github.com/a2aproject/A2A/tree/v1.1.0-rc), an informative candidate reference; candidates are not the released baseline.
- [RFC 9943](https://www.rfc-editor.org/rfc/rfc9943.html), An Architecture for Trustworthy and Transparent Digital Supply Chains (IETF Proposed Standard, June 2026). See also [SCITT](https://datatracker.ietf.org/wg/scitt/about/), [in-toto](https://in-toto.io/), and [SLSA v1.2](https://slsa.dev/spec/v1.2/).
- [IETF agentproto working group](https://datatracker.ietf.org/wg/agentproto/about/) and [draft-ietf-agentproto-usecases-requirements-00](https://datatracker.ietf.org/doc/draft-ietf-agentproto-usecases-requirements/00/), Agentic AI Use Cases and Requirements (November 2026, work in progress).
- [OASF](https://github.com/agntcy/oasf), [WIMSE](https://datatracker.ietf.org/wg/wimse/about/), [AuthZEN](https://openid.net/wg/authzen/), and [AP2](https://ap2-protocol.org/).
