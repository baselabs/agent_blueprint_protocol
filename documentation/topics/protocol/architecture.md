# Architecture

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

This guide is for implementers and host teams. You will learn how the three artifacts, two implementations, and shared conformance corpus fit together.

A host imports a Blueprint and Deployment Manifest together. Federation
TaskEnvelopes use a separate path for task and receipt verification.

## Pipeline

The host obtains the canonical artifacts and prepares its own trust pins,
policy, clock, lifecycle and observed inventory. The verifier checks the
two byte snapshots, signatures, lifecycle, release, supported semantics,
binding observations and bounds. See [host integration](../../how-to/host-integration.md)
for the inputs and their sources.

The host retains the scope of its successful strict import, then uses the
scope to read comparison facts and check calls. It applies those facts
alongside its live policy. Authorization stays separate.

## Implementations and corpus

The Elixir package is the reference implementation. The TypeScript package implements the same published rules. Both consume the same specification and conformance corpus.

The corpus supplies shared inputs and expected projections. It lets maintainers compare both implementations and lets third parties check an independent implementation. A corpus pass establishes agreement for those cases. It does not establish behavior outside the corpus or any host behavior.

## Next steps

- [Run verification in continuous integration](../../how-to/verifying-in-ci.md)
- [Read the security model](../verification/security-model.md)
- [Read the full protocol](../../../spec/protocol.md)
