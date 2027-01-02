# ARD and AI Catalog positioning

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide when linking a Blueprint to a discovery or catalog entry.
Agentic Resource Discovery (ARD) proposes discovery and search. AI Catalog defines a typed container and independently contributed
Trust Manifests. ABP supplies a portable capability and deployment contract;
a discovery entry can reference that artifact without adopting its semantics.

See the [protocol specification](../../../spec/protocol.md) for the
standards references.

## Boundaries

| ABP surface | Discovery-side fact | Relationship |
|---|---|---|
| Artifact identity | Catalog entries have a content digest; URL artifacts hash retrieved bytes and inline data hashes JCS bytes | ABP content digests use a different, domain-separated preimage |
| Signatures | Catalog uses detached compact JWS over a JCS payload, requires the protected `typ` marker, and forbids the protected `b64` header | ABP uses RFC 7797 `b64=false`; signatures are not interchangeable |
| Subject binding | A signed catalog manifest binds its contributor and subject; release coverage compares identifier, type, digest and optional version | These discovery checks do not establish ABP structure, bounds or deployment binding |
| Capability discovery | ARD has capability tokens and JSON-LD extension terms | Tokens do not provide ABP's typed port, bound, effect or evaluation contracts |
| Artifact location | Catalog entries reference `url` or embed `data` | An entry can point at canonical ABP bytes; retrieval does not imply verification |

ARD's normative path is `/.well-known/ard.json`; its predecessor path is an
optional compatibility source. ARD defers cryptography to a declared trust
framework. Neither that framework nor a catalog signature substitutes for
ABP verification, and an ABP pass grants no discovery or execution authority.
