# 0006: the non-authorizing boundary

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Host developers use verification as evidence for their own authorization decisions.

Status: Accepted

## Context

Agent-run blueprints describe capabilities and bindings. The obvious
failure mode of such a protocol is scope creep into authorization: a
"verified" artifact being treated as permission to act. Hosts own
identity, tenancy, policy, and effect authority.

## Decision

The protocol validates structure, canonical bytes, bounds, compatibility,
and evidence, nothing else. Protocol validity never grants authority.
Concretely:

- `reconcile/3`'s result is an `%Evidence{}` record, never a decision;
  its `not_verified` list is non-empty BY CONSTRUCTION, always naming
  the ten host-owned surfaces (tenancy, live policy, authority,
  effect ownership, execution, billing, evaluation truth, signature
  creation time, lifecycle state, and signing-key and signature time validity).
- No authorization-decision vocabulary exists in any shipped
  identifier: no `authorize`/`authorized`, no `:unauthorized` in
  either polarity (source-scan gate).
- Signatures and attestations are evidence; verification never
  authorizes execution.
- Every documented public module states the boundary in its moduledoc;
  internal modules may use `@moduledoc false`. The spec-coverage gate
  enforces this documented-module rule, and usage rules repeat it.

## Consequences

Hosts cannot delegate their authority checks to this package; by
design. The boundary costs a little boilerplate (the stance sentence per
moduledoc) and buys a claim that survives adversarial review: the
package's public surface cannot express permission. Red proofs: the
vocabulary gate reds on a planted `authorize_import/1`; the stance gate
reds on a moduledoc without boundary phrasing.
