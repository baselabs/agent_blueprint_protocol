# Read evidence

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Read the result of a strict import to identify the checks the verifier
performed and the comparisons it omitted. Start with the checked import and
the scope the host retained at import time.

## Open the result with the host's scope

Use `Reconcile.evidence(checked, scope)` or `importEvidence(checked, scope)`.
The scope identifies both artifacts, their byte sources, the policy and the
per-import inputs. A scope supplied alongside an untrusted result is no
substitute for the one retained by the host.

Elixir's checked import is a replayable recipe. Reading the evidence runs
the checks again and compares the scope. TypeScript uses a verifier-issued
handle with private state and compares the supplied scope. Copying the
handle's properties cannot recreate it. An evidence struct, plain object or
serialized report by itself establishes no provenance.

## Read facts by their exact subject

- **Signatures** identify purpose, signer scope, fingerprint, signed content
  digest and snapshot digest. Match all expected subjects independently.
- **Negotiation** records the side and revision. Each extension fact names
  its namespace, lifecycle, disposition and any semantic comparison.
  Retained or quarantined payloads supply no positive semantic evidence.
- **Binding** records the linked release, per-operation observations and
  schema linkage, installed builds and precisely scoped omissions.
- **Procedure** records the compared attempt, boundary and phase. Treat the
  inventory commitment as the verifier's output over that exact inventory
  and context.
- **Bounds and lifecycle** record the effective bounds, clamps and the
  states examined at the supplied clock. The checked call supplies the
  additional per-call obligations.
- **Acknowledgments and `not_verified`** show accepted omissions and facts
  the host still establishes. Preserve unknown values as unknown.

Authorization stays separate. A verified signature under one signer scope
cannot establish another artifact's signature status.

## Next steps

- [Integrate strict import](host-integration.md)
- [Handle typed errors](handling-errors.md)
- [Map older evidence calls](upgrading.md)
