<!-- SPDX-FileCopyrightText: BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

# Agent instructions

Requirements:

- Install the toolchain in `.tool-versions`.
- Keep historical bare tags (`refs/tags/v*`) and package-scoped Hex tags
  (`refs/tags/baselabs_agent_blueprint_protocol-v*`) available for compatibility replay.
- Publish is dispatched from the default branch with one required `release_commit`, a full
  40-hex lowercase SHA reachable from that branch with a successful `qualified` check. The shared
  Hex action qualifies the archives in CI and verifies the same bytes during upload and read-back.
  Publish builds and inspects the npm archive from that commit, refuses differing served bytes and
  existing tags, and uploads only missing archives through environment `publish`. Redispatch the
  same `release_commit` to finish a held release while the qualification is retained. DevOps
  reads packages back, tags the commit from the served docs provenance with each package's scoped tag,
  creates the GitHub releases from `release-assets` including the served docs, and dispatches Pages,
  which deploys only by dispatch. See [contributor release instructions](CONTRIBUTING.md#releases).
- Publication guards run at the point of publication: the pre-push hook
  and CI run the same command,
  `elixir scripts/check_public_privacy.exs scripts/public_privacy.json`.
  The command requires `ABP_PUBLIC_PRIVACY_HMAC_KEY` in its environment;
  CI supplies it from a repository secret. Builds and tests need no
  publication key.

## CI/CD and releases

What the infrastructure owner requires of every product is written once, in its CI
requirements document; the local agent file under the git-excluded planning directory says where
it is. Re-read it whenever you touch a workflow, Dockerfile, release script or secret. It is not
copied here.

- This session's part ends at the default branch. Land through the landing tool and nothing
  else. Never release, deploy, publish, tag a version, dispatch a workflow, push an image by hand,
  or handle a release, publish or CI key. When something should go out, send the infrastructure
  owner one message: repository, full `release_commit`, what goes out, and anything it needs.
  Keep the version commit landable as a landing head, or name a later `qualified` commit with
  the same declared version and package bytes; send that SHA with the release request.
- Write your own workflow changes. Before landing any change to `.github/`, a Dockerfile, a
  release script or anything that touches a secret, send the infrastructure owner the branch and
  head and wait for its review. Any CI/CD, runner, build box or key problem goes to it, not
  around it.
- Nothing that compiles or tests runs on a local workstation. This public repository never uses
  the build box or an organization runner: its checks run only in CI on pinned GitHub-hosted
  runners.
- Never list process arguments: no `ps` with `args` or `-f`, no `/proc/*/cmdline`; use
  `ps -eo pid,etimes,pcpu,comm`. A secret never appears on a command line, in a log or in a
  message; if you see one exposed, tell the infrastructure owner where it sits without copying
  the value.
- Messages to the infrastructure owner: one message per result, complete enough to act on
  without a reply. No acknowledgements and no status notes.
- Every brief to a child agent carries these rules.

## Build and test

- Builds, covering tests and full qualification run only in CI on GitHub-hosted runners.
- Start covering with `python3 scripts/covering_parity.py gate`. It runs the commands in
  [the covering declaration](.github/covering.toml) in workflow order. The gate runner needs
  Python 3.11 or later with PyYAML and venv, git-filter-repo, the toolchain in `.tool-versions`
  and Hex 2.7.0. The declaration records which runner steps require CI.
- After the gate, run the changed-path proof. For Elixir, build the kit with `mix kit.build`
  when the affected tests use it, then run the test files for the changed modules and their
  direct callers with `mix test --warnings-as-errors --formatter ExUnit.CLIFormatter --formatter AgentBlueprintProtocol.TestProgress <test files>`.
  For a workflow change, include `test/architecture/ci_workflow_test.exs`,
  `test/architecture/publish_workflow_test.exs` and `test/architecture/script_invocation_test.exs`.
  For TypeScript, run `mix kit.build` and `node --test --test-reporter=spec <test files>`.
  For changes to the corpus, grammar, registry or packaged files, run the relevant
  `conformance.verify`, `grammar.derivation`, `registry.equality`, or `release.candidate` Mix
  task and the affected packaged examples. Build the kit before a proof that uses it.
- Suite-wide changes (spec, corpus, registry, release metadata, workflows, shared test
  support): land through the landing tool, whose push to `kci/<sha>` runs `ci.yml` in full
  before `main` moves. The full suite runs in CI only.
- A landing is done only when it is clean; cleanup is its last step, not a later task.
  The landing tool removes `kci/<sha>` and retires the landed source branches locally and on
  origin; never delete a landed branch by hand. When it reports the change landed with cleanup
  incomplete, run its sweep and settle anything it still reports before reporting the landing.
  It clears its own run evidence; never delete that by hand. Before reporting the landing:
  this checkout is on `main` at the landed head; no branch the change used remains;
  `git worktree list` shows only this checkout; and the change's outputs are gone (any
  `cover/`, `doc/`, `dist/`, `tmp/`, `artifacts/` or `erl_crash.dump`).
  `git status --short --ignored` then shows nothing the change created beyond dependency caches
  (`deps/`, `_build/`, `node_modules/`).

[CONTRIBUTING.md](CONTRIBUTING.md) describes setup and contributor commands.
