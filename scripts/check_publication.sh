#!/usr/bin/env bash
# SPDX-FileCopyrightText: BaseLabs Holdings LLC
# SPDX-License-Identifier: Apache-2.0

# A registry error is unknown state, never evidence that a version is free.
set -euo pipefail

if [[ "$#" != 0 ]]; then
  echo "::error::Expected no arguments"
  exit 1
fi
: "${VERSION:?The release input reader must provide VERSION}"

HEX_PACKAGE=agent_blueprint_protocol
NPM_PACKAGE=@agent-blueprint-protocol/verifier
NPM_TAG_STEM=${NPM_PACKAGE#@}
NPM_TAG_STEM=${NPM_TAG_STEM//[!abcdefghijklmnopqrstuvwxyz0123456789_]/_}
REMOTE_TAG=$(git ls-remote --tags origin \
  "refs/tags/baselabs_${HEX_PACKAGE}-v${VERSION}" \
  "refs/tags/baselabs_${NPM_TAG_STEM}-v${VERSION}" \
  "refs/tags/v${VERSION}")
if [[ -n "$REMOTE_TAG" ]]; then
  echo "::error::Refusing an existing release tag; use a new version"
  exit 1
fi
echo "Release ${VERSION}: tag absent"

# A name the registry does not have would be created by publishing it. A first
# publication is the owner's decision, so both package names must already exist.
NPM_PACKAGE_STATUS=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --connect-timeout 10 --max-time 30 --header 'Accept: application/vnd.npm.install-v1+json' \
  "https://registry.npmjs.org/${NPM_PACKAGE/\//%2f}")
HEX_PACKAGE_STATUS=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
  --connect-timeout 10 --max-time 30 \
  "https://hex.pm/api/packages/${HEX_PACKAGE}")
echo "Packages: npm HTTP ${NPM_PACKAGE_STATUS}; Hex HTTP ${HEX_PACKAGE_STATUS}"

if [[ "$NPM_PACKAGE_STATUS" != 200 || "$HEX_PACKAGE_STATUS" != 200 ]]; then
  echo "::error::Refusing ${NPM_PACKAGE} or ${HEX_PACKAGE}: package missing or registry state unknown"
  echo "A first publication is the owner's decision; this workflow never creates a package."
  exit 1
fi
