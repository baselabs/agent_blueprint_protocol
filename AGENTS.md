<!-- SPDX-FileCopyrightText: BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

# Agent instructions

Use these instructions when contributing changes to this repository as a coding
agent. Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup, checks and release
requirements.

## Build and test

- Use the toolchain in `.tool-versions`. Builds, covering tests and qualification
  run only in CI on pinned GitHub-hosted runners.
- Start with `python3 scripts/covering_parity.py gate` on the CI runner. It uses
  the order in [the covering declaration](.github/covering.toml).
- Run changed-path tests for the affected modules and their direct callers in
  CI. Build the kit with `mix kit.build` before tests that use it.
- Keep historical bare tags (`refs/tags/v*`) and package-scoped Hex tags
  (`refs/tags/baselabs_agent_blueprint_protocol-v*`) for compatibility replay.

## Publication

The release operator dispatches Publish for an exact `release_commit` on
the default branch with a successful `qualified` CI check. Contributors and
agents never publish, tag, deploy, or dispatch workflows.
