#!/usr/bin/env bash
# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

set -euo pipefail

cd "$(dirname "$0")/.."

# The workflow's custom shell dispatches the ordered covering commands.
# Covering executes this script directly.
if [[ ${1:-} == --dispatch ]]; then
    exec python3 scripts/covering_parity.py gate
fi

export MIX_ENV=test
# Serial Mix. Remove when the pinned Elixir contains d3f4cc8 and b703302.
export MIX_OS_CONCURRENCY_LOCK=0

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

check() {
    local name=$1
    shift
    printf '\nGate: %s\n' "$name"
    "$@"
}

check "Suite toolchain declarations" scripts/toolchain.sh
# This repository's formatter uses no plugins or dependency imports.
check "Elixir formatting" mix format --check-formatted
check "Hex package declaration" elixir scripts/check_package_declaration.exs
check "Portable checkout paths" node scripts/check_checkout.mjs --paths-only
check "npm lock declaration" node scripts/check_npm_declaration.mjs
check "Locked npm dependency tree" npm ci --dry-run --ignore-scripts --no-audit --no-fund
check "npm dependency advisories" npm audit --audit-level=high
check "Locked Mix dependencies" mix deps.get --check-locked
check "Unused Mix dependencies" mix deps.unlock --check-unused
check "Hex dependency advisories" mix hex.audit
check "Locked dependency audit and Elixir lint" mix 'do' deps.audit + credo --strict

# Pinned release commits for actionlint v1.7.12 and gitleaks v8.30.1.
check "Workflow syntax" go run github.com/rhysd/actionlint/cmd/actionlint@914e7df21a07ef503a81201c76d2b11c789d3fca
check "Secret scan over full history" go run github.com/zricethezav/gitleaks/v8@83d9cd684c87d95d656c1458ef04895a7f1cbd8e \
    git --config .gitleaks.toml --redact --no-banner

check "Working-tree specification extraction" elixir scripts/check_spec_extraction.exs
check "Clone candidate for history-filtered specification extraction" git clone --no-local . "$scratch/tree"
check "Extract the standalone specification tree" git -C "$scratch/tree" filter-repo --path spec/ --path priv/conformance
check "Verify the extracted tree renders self-contained" elixir scripts/check_spec_extraction.exs --tree "$scratch/tree"

check "REUSE tool setup" python3 -m venv "$scratch/reuse"
check "Pinned REUSE tool" "$scratch/reuse/bin/python" -m pip --disable-pip-version-check install \
    --quiet --only-binary=:all: 'reuse[charset-normalizer]==6.3.0'
check "License and copyright declarations" "$scratch/reuse/bin/reuse" lint
