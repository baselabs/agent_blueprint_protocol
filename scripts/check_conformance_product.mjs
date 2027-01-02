// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { readFileSync,mkdtempSync,rmSync,cpSync,writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {stream} from './gate_command.mjs';
import assert from 'node:assert/strict';
import {canonical} from '../verifier/results.ts';
import {hash,toTagged} from '../verifier/digest.ts';
import {validateInstance,dialect} from '../verifier/schema.ts';
import {tagged} from '../verifier/plain.ts';
import {documentDigest} from '../verifier/harness.ts';
import '../test/typescript/harness_startup.mjs';
const scratch=mkdtempSync(join(tmpdir(),'abp-conformance-'));
const certified=readFileSync('spec/conformance/certified-results.json');
// The harness enforces per-case deadlines itself; this bound only stops a hung run.
// A full-corpus run took 8.8 s on one hosted macOS runner and over 15 s on another.
function run(args, expected = 0, timeout = 120_000) {
  const result = stream(process.execPath, args, {timeout});
  if (result.error) throw result.error;
  assert.equal(result.status, expected);
  return result;
}
try {
  run(['--test','--test-reporter=spec','test/typescript/conformance.test.mjs']);
  for(const [label,command] of [['escript',['escript','agent_blueprint_protocol_conformance','--serve','--corpus','priv/conformance']],['kit',[process.execPath,'dist/kit/cli.mjs','--serve','--corpus','priv/conformance']]]) {
    const output=join(scratch,label+'.json');
    run(['dist/kit/cli.mjs','conformance','run','--corpus','priv/conformance','--results',output,'--',...command]);
    assert.deepEqual(readFileSync(output),certified,label+' results differ');
  }
  const outcomes={echo:15,duplicate:11,missing:12,extra:13,reordered:14,malformed:15,oversized:16,wrong:19,slow:17,early:18,mismatch:10,projection:19,unclosed:17,inherited:18};
  for(const [stub,status] of Object.entries(outcomes)){const started=Date.now();run(['dist/kit/cli.mjs','conformance','run','--corpus','priv/conformance','--results',join(scratch,'negative.json'),'--timeout-ms','1000','--',process.execPath,'test/external/'+stub+'.mjs'],status);if(stub==='inherited')assert.ok(Date.now()-started<6000,'inherited stdout exceeded shutdown deadline');}
  const claim=join(scratch,'claim.json'),result=join(scratch,'claim-results.json');
  const identity=['--claim',claim,'--implementation','example-verifier','--implementation-version','1','--source','https://example.com/source','--platform','example-platform','--date','2026-11-10'];
  const adapter=[process.execPath,'dist/kit/cli.mjs','--serve','--corpus','priv/conformance'];
  run(['dist/kit/cli.mjs','conformance','run','--corpus','priv/conformance','--results',result,...identity,'--',...adapter]);
  const document=JSON.parse(readFileSync(claim,'utf8'));
  assert.equal(document.results_digest,documentDigest(readFileSync(result,'utf8')));
  assert.equal(validateInstance(tagged(JSON.parse(readFileSync('spec/conformance/claim.schema.json','utf8'))),tagged(document),dialect()).ok,true);
  const prior=join(scratch,'prior');cpSync('priv/conformance',prior,{recursive:true});
  const index=JSON.parse(readFileSync(join(prior,'index.json'),'utf8'));delete index.corpus_digest;index.bool_extra=!index.bool_extra;index.corpus_digest=toTagged(hash('corpus_index',Buffer.from(canonical(index))));
  writeFileSync(join(prior,'index.json'),canonical(index));
  const priorAdapter=[process.execPath,'dist/kit/cli.mjs','--serve','--corpus',prior];
  run(['dist/kit/cli.mjs','conformance','run','--corpus',prior,'--results',result,...identity,'--',...priorAdapter],2);
  run(['dist/kit/cli.mjs','conformance','run','--corpus',prior,'--results',result,...identity,'--prior-corpus-digest',index.corpus_digest,'--',...priorAdapter],2);
  run(['dist/kit/cli.mjs','conformance','run','--corpus',join(scratch,'absent'),'--',...adapter],2);
  assert.deepEqual(readFileSync('dist/release-history.json'),readFileSync('priv/release-history.json'));
  run(['dist/kit/cli.mjs','conformance','run','--corpus','priv/conformance','--results',result,...identity,'--prior-corpus-digest',document.corpus_digest,'--',...adapter]);
  // This batch runs the full corpus once per mutation.
  run(['scripts/check_reconcile_mutations.mjs'], 0, 60_000);
  console.log('conformance product: schemas, both adapters, certified results, and 14 adapter denials passed');
}finally{rmSync(scratch,{recursive:true,force:true});}
