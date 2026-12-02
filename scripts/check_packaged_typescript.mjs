// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {capture} from './gate_command.mjs';
import {run} from './run_package_typescript_examples.mjs';
import {npmCli} from './npm.mjs';
const scratch=mkdtempSync(join(tmpdir(),'abp-typescript-examples-'));
try {
  const packed=capture(process.execPath,[npmCli(),'pack','.','--ignore-scripts','--json','--pack-destination',scratch],{encoding:'utf8'});
  if(packed.status!==0)throw new Error(packed.stdout+packed.stderr);
  const archive=join(scratch,JSON.parse(packed.stdout)[0].filename);
  run(archive,['README.md','documentation/tutorials/typescript.md']);
} finally { rmSync(scratch,{recursive:true,force:true}); }
