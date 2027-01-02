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

## Clean-checkout setup on a CI runner

Build and test on pinned GitHub-hosted runners. On a workstation, use static
inspection, actionlint, and the shell toolchain reader. Keep bare and scoped
release tags for compatibility replay. Fetch missing tags with
`git fetch --tags origin`. Unshallow a shallow checkout first with
`git fetch --unshallow origin`.

Use these commands on the CI runner.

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

CI builds both packages and runs their notebook, doctest, Elixir snippet,
and TypeScript example gates on Linux, macOS, and Windows. Compatibility
replay uses earlier release censuses and signed 0.8.x goldens from Git
tags.

On the runner, after `npm run build`, verify the exact local archives.

```sh
VERSION=$(node scripts/release_artifact_info.mjs version)
mix hex.build --output package.tar
npm pack . --ignore-scripts --pack-destination .
elixir scripts/verify_release_packages.exs --local package.tar "agent-blueprint-protocol-verifier-$VERSION.tgz"
```

Local mode checks the npm archive's root files against the checked-out commit
and uses the two local archives. To replay from published archives, fetch the
release tags in the source checkout, set `VERSION` to the published version,
and run this on the CI runner.

```sh
elixir scripts/verify_release_packages.exs --registry "$VERSION"
```

Registry mode checks the Hex API release checksum and npm `dist.integrity`
before extraction. Both modes run the package example gates and compatibility
replay. The Hex package also ships `scripts/consumer_examples.exs`, which
runs the four package example gates using only the installed package.

Code fences use only the language as their info string. Mark a non-runnable excerpt with `<!-- fragment -->` on the line directly before its opening fence. The comment stays invisible in rendered documentation; the package example gates skip that block. Any other fence info suffix is an error, even on a marked fragment.

The example gallery and README compare every displayed JSON member with the `priv/examples` file linked in the same section, including signatures. A reading excerpt can select complete top-level members with an `<!-- example-fields: member_name other_member -->` comment directly before its JSON fence; every selected member is compared in full.

Run `mix conformance.verify` from the repository root on the CI runner.
It prints a canonical aggregate report. Exit `0` means agreement,
`1` means disagreement, and `2` means invalid usage or corpus data.

CI runs separate quality partitions for conformance, packages, and analysis.
The [CI workflow](.github/workflows/ci.yml) lists the commands in each
partition. The coverage threshold is 100% coverage.

The pre-push hook and CI apply the publication privacy guard. Builds and
tests need no publication key.

Regenerate release metadata after specification, corpus, or registry changes with `mix run scripts/generate_release_metadata.exs`.

## Releases

A release commit carries equal Hex and npm versions and current release metadata,
install commands, documentation links, and notebook targets. Use the scoped Hex
tag for new source and shared release asset links. Base the changelog's new
comparison on the previous release's actual tag, end it at the new Hex tag, and
advance the Unreleased comparison to that tag. Keep earlier comparisons intact.

The release operator dispatches **Publish** from the default branch with
one input, `release_commit`. It is the exact 40-character lowercase Git SHA
reachable from that branch with a successful `qualified` CI check. Publish
checks matching versions and refuses existing release tags. A final release
must pass `mix release.promote --check-final` against its candidate.

The shared Hex action qualifies the package and ExDoc archives. The docs
archive carries a root `release.json` with the package, version, and qualified
commit. Publish checks the retained qualification, builds and checks the npm
archive, and uploads through environment `publish`.

A second dispatch with the same `release_commit` finishes a held release
after registry approval. The qualification archives are retained for seven
days. Any requalification must match package bytes that already serve.

The read-back job checks the served packages and docs, then assembles the
GitHub release assets. The release operator reads the registries back and
creates each release at the commit named in the served docs. New tags use
`baselabs_agent_blueprint_protocol-v<version>` for Hex and
`baselabs_agent_blueprint_protocol_verifier-v<version>` for npm. Existing bare
tags remain valid. No workflow creates a release or tag.

The release operator dispatches Pages from the default branch after release
read-back. Pages accepts only `workflow_dispatch` and uses its own
`github-pages` environment. No tag push or workflow event starts Pages.
Contributors and agents never publish, tag, deploy, or dispatch workflows.

## Registry changes

Product and third-party registrations live in host support. For a
protocol-owned registration, follow the
[registry policy](spec/registry/OPERATIONS.md) and use the
[registry request form](https://github.com/baselabs/agent_blueprint_protocol/issues/new?template=registry_request.yml).

## Next steps

- [Quickstart](documentation/tutorials/quickstart.md)
- [TypeScript guide](documentation/tutorials/typescript.md)
- [Conformance guide](documentation/how-to/conformance.md)
- [Stability policy](documentation/topics/releases/stability.md)
