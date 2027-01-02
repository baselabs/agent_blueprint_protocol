# Verify releases

<!-- SPDX-FileCopyrightText: 2026 BaseLabs Holdings LLC
     SPDX-License-Identifier: Apache-2.0 -->

Use this guide to authenticate release downloads before installing them.
Compare the GitHub assets with the Hex and npm registry checksums, then
check the corpus and documentation provenance.

Start in an empty directory. Use a POSIX shell with Node.js 24 or newer,
npm, `tar`, GitHub CLI (`gh`), and GNU `sha256sum`. Set these values once in
the same shell for the release you verify.

```sh
VERSION=1.6.0-rc.1
RELEASE_TAG="baselabs_agent_blueprint_protocol-v$VERSION"
```

## Verify SHA256SUMS and registry bytes

Download the assets from the Hex package's GitHub release. Stop if any
listed file fails the checksum check.

```sh
gh release download "$RELEASE_TAG" --repo baselabs/agent_blueprint_protocol &&
sha256sum --check SHA256SUMS
```

Compare the downloaded Hex tar with the checksum returned by Hex's release
API. This reads the local tar directly.

```sh
node --input-type=module -e '
  import { createHash } from "node:crypto";
  import { readFileSync } from "node:fs";
  const version = process.argv[1];
  const response = await fetch(`https://hex.pm/api/packages/agent_blueprint_protocol/releases/${version}`);
  if (!response.ok) throw new Error(`Hex returned ${response.status}`);
  const { checksum } = await response.json();
  const actual = createHash("sha256").update(readFileSync(`agent_blueprint_protocol-${version}.tar`)).digest("hex");
  if (typeof checksum !== "string" || actual !== checksum.toLowerCase()) {
    throw new Error("Hex archive checksum mismatch");
  }
  console.log(actual);
' "$VERSION"
```

Compare the downloaded npm tgz with the registry's `dist.integrity`.
The release uses SHA-512 SRI, written as `sha512-` followed by base64.

```sh
EXPECTED=$(npm view "@agent-blueprint-protocol/verifier@$VERSION" dist.integrity) &&
ACTUAL=$(node -e '
  const {createHash} = require("node:crypto");
  const {readFileSync} = require("node:fs");
  console.log("sha512-" + createHash("sha512").update(readFileSync(process.argv[1])).digest("base64"));
' "agent-blueprint-protocol-verifier-$VERSION.tgz") &&
test -n "$EXPECTED" && test "$ACTUAL" = "$EXPECTED"
```

A successful comparison exits `0`. In a project that has the exact npm
release installed and locked, run `npm audit signatures` to check registry
signatures and provenance attestations. Keep the verified
`release-manifest.json` with your build inputs for
[installed-package checks](verifying-in-ci.md).

## Compare release metadata and corpus identity

The package release metadata includes package_version and corpus_digest. The conformance index also includes corpus_digest. The values must match.

For the Hex package, extract the package archive, then compare priv/release-metadata.json with priv/conformance/index.json:

```sh
VERSION=1.6.0-rc.1
mkdir -p hex-wrapper hex-package
tar -xf "agent_blueprint_protocol-$VERSION.tar" -C hex-wrapper
tar -xzf hex-wrapper/contents.tar.gz -C hex-package
node --input-type=module -e 'import fs from "node:fs"; const [version, metadataPath, indexPath] = process.argv.slice(1); const m = JSON.parse(fs.readFileSync(metadataPath, "utf8")); const i = JSON.parse(fs.readFileSync(indexPath, "utf8")); if (m.package_version !== version || m.corpus_digest !== i.corpus_digest) process.exit(1); console.log(m.package_version + " " + m.corpus_digest);' "$VERSION" hex-package/priv/release-metadata.json hex-package/priv/conformance/index.json
```

For the npm package, compare dist/release-metadata.json with dist/corpus/index.json after installing the exact version:

```sh
VERSION=1.6.0-rc.1
node --input-type=module -e 'import fs from "node:fs"; const [version, metadataPath, indexPath] = process.argv.slice(1); const m = JSON.parse(fs.readFileSync(metadataPath, "utf8")); const i = JSON.parse(fs.readFileSync(indexPath, "utf8")); const p = JSON.parse(fs.readFileSync("node_modules/@agent-blueprint-protocol/verifier/package.json", "utf8")); if (p.version !== version || m.package_version !== version || m.corpus_digest !== i.corpus_digest) process.exit(1); console.log(m.package_version + " " + m.corpus_digest);' "$VERSION" node_modules/@agent-blueprint-protocol/verifier/dist/release-metadata.json node_modules/@agent-blueprint-protocol/verifier/dist/corpus/index.json
```

A mismatch in the installed package version or either corpus identity exits `1`.

## Verify the standalone asset on its own

GitHub reports a SHA-256 digest for each release asset. This public-API recipe queries the expected digest, downloads the matching archive, compares the bytes, and saves the verified file. Run it in a fresh directory. It refuses to overwrite an existing file.

Set `VERSION` to the package version and `RELEASE_TAG` to the exact Hex tag
shown on its GitHub release. New Hex releases use
`baselabs_agent_blueprint_protocol-v<version>`. Historical releases may use
`v<version>`. Use those same values throughout these GitHub verification steps.

```sh
node --input-type=module -e '
  import { createHash } from "node:crypto";
  import { writeFileSync } from "node:fs";
  const [version, tag] = process.argv.slice(1);
  const response = await fetch(`https://api.github.com/repos/baselabs/agent_blueprint_protocol/releases/tags/${encodeURIComponent(tag)}`);
  if (!response.ok) throw new Error(`GitHub returned ${response.status}`);
  const release = await response.json();
  const filename = `verifier-${version}.tar.gz`;
  const asset = release.assets.find(item => item.name === filename);
  if (!asset || typeof asset.digest !== "string") throw new Error("Release asset or digest missing");
  const download = await fetch(asset.browser_download_url);
  if (!download.ok) throw new Error(`Download returned ${download.status}`);
  const bytes = new Uint8Array(await download.arrayBuffer());
  const actual = "sha256:" + createHash("sha256").update(bytes).digest("hex");
  if (actual !== asset.digest) throw new Error("Release asset digest mismatch");
  writeFileSync(filename, bytes, {flag: "wx"});
  console.log(actual);
' "$VERSION" "$RELEASE_TAG"
```

The command prints the matching digest and exits `0`; a missing asset, failed download, or mismatch exits nonzero. The archive contains `release-metadata.json` and `conformance/index.json` for the same corpus comparison. Run these recipes in a fresh working directory; keep verified archives deliberately or remove the downloaded archives and extracted example directories when finished.

## Verify served docs provenance

Each release is built from one qualified commit. The published source commit is
recorded as `commit` in the docs archive's root `release.json` and identified by
the GitHub release's version tag. The manifest also names the package and version.

The GitHub release includes the served docs archive as
`agent_blueprint_protocol-<version>-docs.tar.gz` or, for earlier releases,
`hex-docs-<version>.tar.gz`. Verify its digest in SHA256SUMS using the recipe
above. This step needs Git and an existing source checkout with the project's
`origin`. Set `SOURCE_CHECKOUT` to its absolute path. Run these commands
from the directory with the verified archive.

```sh
DOCS_ARCHIVE="agent_blueprint_protocol-$VERSION-docs.tar.gz"
git -C "$SOURCE_CHECKOUT" fetch origin tag "$RELEASE_TAG" &&
COMMIT=$(git -C "$SOURCE_CHECKOUT" rev-parse "refs/tags/$RELEASE_TAG^{commit}") &&
test -n "$COMMIT" || exit 1
mkdir hex-docs &&
tar -xzf "$DOCS_ARCHIVE" -C hex-docs &&
node --input-type=module -e '
  import fs from "node:fs";
  const [version, commit] = process.argv.slice(1);
  const manifest = JSON.parse(fs.readFileSync("hex-docs/release.json", "utf8"));
  if (manifest.package !== "agent_blueprint_protocol" || manifest.version !== version ||
      !/^[0-9a-f]{40}$/.test(manifest.commit) || manifest.commit !== commit) {
    throw new Error("Docs provenance does not match the release tag");
  }
  if (!fs.existsSync("hex-docs/index.html")) throw new Error("Docs index missing");
  console.log("Verified docs provenance");
' "$VERSION" "$COMMIT"
```

The command exits nonzero if the package, version, source commit, or docs index
does not match. Remove the extracted `hex-docs` directory when finished.

The published docs archive carries the commit used to build it. Keep it if
you need to reproduce the provenance check later.

## Next steps

- [Conformance guide](conformance.md)
- [Compatibility](../topics/releases/stability.md)
