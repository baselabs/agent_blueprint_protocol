// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (path) => JSON.parse(readFileSync(path, 'utf8'));
const manifest = read('package.json');
const lock = read('package-lock.json');

for (const field of [
  'name', 'version', 'license', 'bin', 'engines', 'dependencies', 'devDependencies',
  'optionalDependencies', 'peerDependencies', 'peerDependenciesMeta',
]) {
  assert.deepEqual(
    lock.packages[''][field], manifest[field], `package-lock.json root ${field} differs from package.json`,
  );
}

for (const field of ['name', 'version']) {
  assert.equal(lock[field], manifest[field], `package-lock.json ${field} differs from package.json`);
}
