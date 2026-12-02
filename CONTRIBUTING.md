# Contributing

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide to set up a source checkout, validate a change, or prepare a
release. Contributions are licensed under Apache-2.0, and
every commit carries a Developer Certificate of Origin sign-off (`git commit -s`). See
[spec/IPR.md](spec/IPR.md).

## Prerequisites

Install the development tooling declared in `.tool-versions`. For runtime
and compiler support, see [compatibility](documentation/topics/releases/stability.md).

## Clean-checkout setup

Keep the repository release tags available because compatibility replay checks released versions. Fetch missing tags with `git fetch --tags origin` (and unshallow a shallow checkout first with `git fetch --unshallow origin`). Then prepare both toolchains:

```sh
mix deps.get --check-locked
npm ci --ignore-scripts --no-audit --no-fund
npm run build
```

A standalone `mix typescript.guide` check also requires the npm dependencies and generated package from `npm run build`.

## CI and checks

Qualification starts only on a push to `kci/**`. A change reaches the default
branch only after `qualified` has required every other job to succeed.
Pull requests, default-branch pushes, tags, and dispatches do not start CI.
This repository uses pinned GitHub-hosted runners for all builds and tests.
Workstation checks are limited to static inspection, actionlint, and the shell
toolchain reader.

`scripts/toolchain.sh` is the only reader of `.tool-versions`. CI reads its
defaults and compatibility lanes once in `toolchain`; runtime setup uses
those outputs, strict BEAM versions, and installed-version checks. Publish
and published-package checks use the same reader. CI also runs:

```sh
mix format --check-formatted
mix compile --warnings-as-errors
mix docs --warnings-as-errors
mix typescript.guide
```

CI builds both consumer packages and runs their own notebook, doctest, Elixir
snippet, and TypeScript example gates on Linux, macOS, and Windows before a tag,
then replays every earlier release census and the signed 0.8.x goldens through
the installed Hex and npm verifiers. The corresponding CI verification after
`npm run build` is:

```sh
VERSION=$(node scripts/release_artifact_info.mjs version)
mix hex.build --output package.tar
npm pack . --ignore-scripts --pack-destination .
elixir scripts/verify_release_packages.exs --local package.tar "agent-blueprint-protocol-verifier-$VERSION.tgz"
```

Remove the two archives after verification. Local mode consumes those exact
builds without contacting either package registry and checks the npm archive's
root files against the checked-out commit. For a published version,
use `elixir scripts/verify_release_packages.exs --registry VERSION` with that
release's version. Registry mode checks the Hex API release checksum and npm
`dist.integrity` before extraction.
The extracted Hex package supplies all four gates, and both packages supply
their own example documents. Both modes extract archives in-process and run the
same gates over the extracted bytes. The replay reads released inputs from the
checkout's Git tags; keep those tags available in either mode. The Hex package
also ships `scripts/consumer_examples.exs`, which runs the four package gates
alone and loads nothing outside the package.

Code fences use only the language as their info string. Mark a non-runnable excerpt with `<!-- fragment -->` on the line directly before its opening fence. The comment stays invisible in rendered documentation; the package example gates skip that block. Any other fence info suffix is an error, even on a marked fragment.

The example gallery and README compare every displayed JSON member with the `priv/examples` file linked in the same section, including signatures. A reading excerpt can select complete top-level members with an `<!-- example-fields: member_name other_member -->` comment directly before its JSON fence; every selected member is compared in full.

To run the corpus from the repository checkout:

```sh
mix conformance.verify
```

The command prints a canonical aggregate report. Exit `0` means agreement, `1` means disagreement, `2` means invalid usage or corpus data, and `3` means an internal error.

CI runs the complete quality checks with:

```sh
mix quality
```

The coverage threshold is 100% coverage.

The build-free publication privacy guard runs separately in the repository's pre-push hook and CI. Both run `elixir scripts/check_public_privacy.exs scripts/public_privacy.json`. The command requires `ABP_PUBLIC_PRIVACY_HMAC_KEY` in its environment. CI supplies it from a repository secret only to that step. Builds and tests need no publication key.

Regenerate release metadata after specification, corpus, or registry changes with `mix run scripts/generate_release_metadata.exs`.

## Releases

A release commit carries equal Hex and npm versions and current release metadata,
install commands, documentation links, and notebook targets. Use the scoped Hex
tag for new source and shared release asset links. Base the changelog's new
comparison on the previous release's actual tag, end it at the new Hex tag, and
advance the Unreleased comparison to that tag. Keep earlier comparisons intact.

Maintainers dispatch **Publish** from the default branch with one required input,
`release_commit`, a full 40-hex lowercase SHA. Publish verifies ancestry,
a successful `qualified` check on that SHA, matching source versions, and the
absence of both package-scoped tags and the historical bare tag. Both package
names must already exist. A final release must pass
`mix release.promote --check-final` against its candidate.

On `kci/**`, the shared Hex action qualifies the package and ExDoc archives
against `.github/hex-packages.json`. The docs archive contains a root
`release.json` naming the package, version, and qualified commit. Publish
selects the earliest successful qualification on that commit that still
retains the archives. Its build job uses the `scripts/toolchain.sh` reader,
builds and inspects the npm archive, and runs the consumer checks against that
archive and the qualified Hex package.

The `upload` job runs in environment `publish`. It stages missing npm
versions with npm trusted publishing and provenance. An accepted stage ends
the run green with the `upload` output `publication` set to `staged` and
the staged archive's integrity in the job summary, titled "Staged for
approval"; Hex upload and read-back do not run. A refused stage fails the
job. After npm approval, dispatch Publish again
with the same `release_commit`. Publish verifies the served npm bytes and
exercises the installed verifier before Hex upload.

For Hex, the shared action verifies the qualification artifact and checks
that the package exists. It uses the BaseLabs organization inventory to
refuse versions already released for the same OTP application. It plans
against the served package and docs before exchanging a package-scoped
token and uploading any missing archives. The organization read key
`HEX_ORG_KEY_PUBLISH_API_READ` is an environment secret passed only to the
shared action's upload step. Maintainers configure the trusted publishers
for `publish.yml` and environment `publish`. The environment admits only the
default branch; each job runs only when a release owner dispatched it.

A second dispatch with the same `release_commit` finishes a held release
after approval on npmjs.com or Hex. The qualification archives are retained
for seven days. Requalification after expiry can resume publication only
if the archives match bytes already served.

The `read-back` job verifies the served Hex package and docs against the same
qualification, verifies npm integrity, and assembles `release-assets`. The
bundle contains both packages, the served
`agent_blueprint_protocol-<version>-docs.tar.gz`, the standalone verifier,
`release-manifest.json`, certified results, and SHA256SUMS. Separate jobs
exercise the published packages on Linux, macOS, and Windows.

No workflow creates a release or tag. Maintainers read both registries back,
create the new tags `baselabs_agent_blueprint_protocol-v<version>` for Hex and
`baselabs_agent_blueprint_protocol_verifier-v<version>` for npm at the published
docs commit, and create each GitHub release from the verified assets. Release
notes come from the version section of the shipped changelog. Existing bare
tags remain valid. Pages accepts only `workflow_dispatch` from the default
branch and uses its own `github-pages` environment.
No tag push or workflow event starts Pages.

## Next steps

- [Quickstart](documentation/tutorials/quickstart.md)
- [TypeScript guide](documentation/tutorials/typescript.md)
- [Conformance guide](documentation/how-to/conformance.md)
- [Stability policy](documentation/topics/releases/stability.md)
