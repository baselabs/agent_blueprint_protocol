// SPDX-FileCopyrightText: BaseLabs Holdings LLC
// SPDX-License-Identifier: Apache-2.0

import { readFileSync,existsSync,mkdtempSync,mkdirSync,writeFileSync,rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {capture} from './gate_command.mjs';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
const git=args=>{const r=capture('git',args,{maxBuffer:20_000_000});if(r.status!==0)throw Error('release promotion: git reference unavailable');return r.stdout;};
const hash=bytes=>createHash('sha1').update('blob '+bytes.length+'\0').update(bytes).digest('hex');
const paths=()=>git(['ls-files','--cached','--others','--exclude-standard','-z']).toString().split('\0').filter(Boolean);
const compatibilityPath='documentation/topics/releases/stability.md';
const hexTagPrefix='baselabs_agent_blueprint_protocol-v';
const candidateTagPattern=new RegExp(`^(?:${hexTagPrefix}|v)((\\d+\\.\\d+\\.\\d+)-rc\\.(\\d+))$`);

function latestCandidate(final){
  if(!/^\d+\.\d+\.\d+$/.test(final))throw Error('release promotion: expected a final version');
  const tags=git(['tag','--list',hexTagPrefix+final+'-rc.*','v'+final+'-rc.*'])
    .toString().split('\n');
  let latest;
  let latestNumber=-1n;
  for(const tag of tags){
    const candidate=tag.match(candidateTagPattern);
    if(!candidate)continue;
    const number=BigInt(candidate[3]);
    if(number>latestNumber||(number===latestNumber&&tag.startsWith(hexTagPrefix))){
      latest=tag;
      latestNumber=number;
    }
  }
  if(!latest)throw Error('A final release requires a candidate tag');
  return latest;
}

function promoteVersionPins(source,rc,final){
  const legacyLinks=/(https:\/\/github\.com\/baselabs\/agent_blueprint_protocol\/(?:blob|tree|releases\/(?:download|tag))\/|https:\/\/raw\.githubusercontent\.com\/baselabs\/agent_blueprint_protocol\/)v([^/\s)"'#?]+)/g;
  return source.replace(legacyLinks,(link,base,version)=>
    version===rc ? base+hexTagPrefix+rc : link
  ).replaceAll(rc,final);
}

// The final release adds its own dated entry directly above the candidate's
// entry; every earlier entry, the candidate's included, stays byte-identical.
function changelogPromotes(a,b,rc,final,candidateTag){
  // Promotion also advances Unreleased and adds exactly the final comparison.
  // Every candidate and earlier reference stays byte-identical.
  const unreleased=a.match(/^\[Unreleased\]: (https:\/\/github\.com\/[^/\s]+\/[^/\s]+)\/compare\/([^\s]+)\.\.\.HEAD$/m);
  if(!unreleased&&/^\[Unreleased\]:/m.test(a))return false;
  if(unreleased){
    if(unreleased[2]!==candidateTag)return false;
    const base=unreleased[1];
    const finalTag=hexTagPrefix+final;
    const finalLink='['+final+']: '+base+'/compare/'+candidateTag+'...'+finalTag+'\n';
    const finalUnreleased='[Unreleased]: '+base+'/compare/'+finalTag+'...HEAD';
    if(!b.includes('\n'+finalLink)||!b.includes('\n'+finalUnreleased+'\n'))return false;
    b=b.replace('\n'+finalLink,'\n').replace(finalUnreleased,unreleased[0]);
  }
  const headings=[...a.matchAll(/^## \[(?!Unreleased\])[^\n]+/gm),...b.matchAll(/^## \[(?!Unreleased\])[^\n]+/gm)];
  if(headings.some(([heading])=>!/^## \[[^\]]+\] - \d{4}-\d{2}-\d{2}$/.test(heading)))return false;
  const escape=s=>s.replaceAll('.','\\.');
  const entry=b.match(new RegExp('^## \\['+escape(final)+'\\] - \\d{4}-\\d{2}-\\d{2}\\n[\\s\\S]*?(?=^## \\[)','m'));
  if(!entry)return false;
  const at=b.indexOf(entry[0]);
  return b.slice(0,at)+b.slice(at+entry[0].length)===a&&b.indexOf('## ['+rc+']')===at+entry[0].length;
}
// This classifier owns both the promotion diff policy and the candidate
// tree check. A frozen file cannot shed a candidate version at promotion.
function promotionRule(path){
  // Repository metadata that no package carries and no release gate executes
  // may differ. Workflows stay frozen: the release commit's own workflows
  // produce the qualification Publish requires.
  if(path==='.github/dependabot.yml'||path.startsWith('.github/ISSUE_TEMPLATE/'))return 'repository';
  if(path===compatibilityPath)return 'compatibility';
  // Namespace pages also carry release-pinned documentation links.
  if(path.startsWith('site/extensions/'))return 'version';
  if(['mix.exs','package.json','package-lock.json','README.md'].includes(path)||['documentation/','docs/','site/'].some(dir=>path.startsWith(dir)))return 'version';
  if(path==='priv/release-metadata.json')return 'metadata';
  if(path==='priv/release-history.json')return 'history';
  if(path==='CHANGELOG.md')return 'changelog';
  return 'frozen';
}
function check(changes,rc,final,candidateTag=hexTagPrefix+rc){
  const denied=[];
  for(const [path,before,after] of changes){
    if(before===null||after===null){denied.push(path);continue;}
    const a=before.toString(),b=after.toString();
    switch(promotionRule(path)){
      case 'version':
        if(promoteVersionPins(a,rc,final)!==b)denied.push(path);break;
      case 'metadata':{
        // The published manifest derives package checksums from the promoted
        // archives. The source metadata allows only the version fields to move.
        const old=JSON.parse(a),next=JSON.parse(b);old.package_version=final;old.verifier_kit.version=final;
        if(JSON.stringify(old)!==JSON.stringify(next))denied.push(path);break;
      }
      case 'history':{
        const old=JSON.parse(a),next=JSON.parse(b);const row=old.rows.find(x=>x.package_version===rc);
        old.rows.push({...row,package_version:final});
        if(!row||JSON.stringify(old)!==JSON.stringify(next))denied.push(path);break;
      }
      case 'changelog':
        if(!changelogPromotes(a,b,rc,final,candidateTag))denied.push(path);break;
      case 'compatibility':{
        const line=final.split('.').slice(0,2).join('.')+'.x';
        const rcRow='| '+rc+' | yes |\n';
        const finalRow='| '+line+' | yes |\n';
        const normalized=promoteVersionPins(a.replace(rcRow,a.includes(finalRow)?'':finalRow),rc,final);
        if(normalized!==b)denied.push(path);break;
      }
      case 'frozen':denied.push(path);
    }
  }
  if(denied.length)throw Error('release promotion: forbidden differences: '+denied.join(', '));
}
function checkTree(entries,version){
  if(!/^\d+\.\d+\.\d+-/.test(version))return;
  const denied=entries.filter(([path,bytes])=>promotionRule(path)==='frozen'&&bytes.includes(version)).map(([path])=>path);
  if(denied.length)throw Error('release promotion: frozen files name candidate '+version+': '+denied.join(', '));
}
function checkCurrentTree(){
  const version=readFileSync('mix.exs','utf8').match(/@version\s+"([^"]+)"/)[1];
  checkTree(paths().filter(path=>promotionRule(path)==='frozen'&&existsSync(path)).map(path=>[path,readFileSync(path)]),version);
}
function seeded(){
  const scratch=mkdtempSync(join(tmpdir(),'abp-promotion-'));
  try {mkdirSync(join(scratch,'lib'));const path='lib/agent_blueprint_protocol.ex',source=readFileSync(path);writeFileSync(join(scratch,path),Buffer.concat([source,Buffer.from('\n# example changed bytes\n')]));
    return [path,source,readFileSync(join(scratch,path))];
  }finally{rmSync(scratch,{recursive:true,force:true});}
}
function selfTest(){
  const rc='1.0.0-rc.1',final='1.0.0';
  const metadata={package_version:rc,verifier_kit:{version:rc},corpus_digest:'unchanged'};
  const promotedMetadata={...metadata,package_version:final,verifier_kit:{version:final}};
  check([['priv/release-metadata.json',Buffer.from(JSON.stringify(metadata)),Buffer.from(JSON.stringify(promotedMetadata))]],rc,final);
  assert.throws(()=>check([['priv/release-metadata.json',Buffer.from(JSON.stringify(metadata)),Buffer.from(JSON.stringify({...promotedMetadata,corpus_digest:'changed'}))]],rc,final),/forbidden differences/);
  const checksum='sha-256:'+'A'.repeat(43);
  const contaminated={...promotedMetadata,package_checksums:{hex:checksum,npm:checksum}};
  assert.throws(()=>check([['priv/release-metadata.json',Buffer.from(JSON.stringify(metadata)),Buffer.from(JSON.stringify(contaminated))]],rc,final),/forbidden differences/);
  assert.equal(promotionRule('site/extensions/example/index.html'),'version');
  assert.equal(promotionRule('README.md'),'version');
  assert.equal(promotionRule(compatibilityPath),'compatibility');
  assert.equal(promotionRule('SECURITY.md'),'frozen');
  check([['mix.exs',Buffer.from('@version "'+rc+'"'),Buffer.from('@version "'+final+'"')]],rc,final);
  const readme=Buffer.from('# Example\n\n{:agent_blueprint_protocol, "~> '+rc+'"}\n\nnpm install @agent-blueprint-protocol/verifier@'+rc+'\nnpx @agent-blueprint-protocol/verifier@'+rc+' --help\n');
  checkTree([['README.md',readme]],rc);
  const compatibility=Buffer.from('# Compatibility\n\nPackage: '+rc+'\n\n| Version | Supported |\n| --- | --- |\n| '+rc+' | yes |\n| 1.0.x | yes |\n| 0.8.x | yes |\n');
  const finalReadme=Buffer.from(readme.toString().replaceAll(rc,final));
  const finalCompatibility=Buffer.from(compatibility.toString().replace('| '+rc+' | yes |\n','').replaceAll(rc,final));
  const rcHeading='## ['+rc+']';
  const changelog='# Changelog\n\n'+rcHeading+' - 2026-11-11\n\nCandidate package.\n\n## [0.8.4] - 2026-10-01\n\nEarlier package.\n';
  const finalChangelog=changelog.replace(rcHeading,'## ['+final+'] - 2026-12-01\n\nPromotes '+rc+' unchanged.\n\n'+rcHeading);
  check([['CHANGELOG.md',Buffer.from(changelog),Buffer.from(finalChangelog)]],rc,final);
  const base='https://github.com/example/project';
  const finalTag='baselabs_agent_blueprint_protocol-v'+final;
  for(const candidateTag of ['v'+rc,'baselabs_agent_blueprint_protocol-v'+rc]){
    const candidateLink='['+rc+']: '+base+'/compare/v0.8.4...'+candidateTag;
    const linked=changelog+'\n[Unreleased]: '+base+'/compare/'+candidateTag+'...HEAD\n'+candidateLink+'\n';
    const finalLink='['+final+']: '+base+'/compare/'+candidateTag+'...'+finalTag;
    const finalLinked=finalChangelog+'\n[Unreleased]: '+base+'/compare/'+finalTag+'...HEAD\n'+finalLink+'\n'+candidateLink+'\n';
    const checkLinks=after=>check([['CHANGELOG.md',Buffer.from(linked),Buffer.from(after)]],rc,final,candidateTag);
    checkLinks(finalLinked);
    for(const altered of [
      finalLinked.replace(finalLink,finalLink.replace(candidateTag,'v0.8.4')),
      finalLinked.replace(candidateLink,candidateLink.replace('v0.8.4','v0.8.3')),
      finalLinked.replace(finalTag+'...HEAD',candidateTag+'...HEAD'),
      finalLinked.replaceAll(finalTag,'v'+final),
      finalLinked.replace('Earlier package.','Edited earlier package.')
    ])assert.throws(()=>checkLinks(altered),/forbidden differences/);
  }
  const sourceLink='https://github.com/baselabs/agent_blueprint_protocol/blob/';
  const historicalLink=sourceLink+'v0.8.4/spec/protocol.md';
  const legacyPins=Buffer.from(sourceLink+'v'+rc+'/spec/protocol.md\n'+historicalLink);
  const nextPins=Buffer.from(sourceLink+finalTag+'/spec/protocol.md\n'+historicalLink);
  check([['README.md',legacyPins,nextPins]],rc,final,'v'+rc);
  assert.throws(()=>check([['README.md',legacyPins,Buffer.from(nextPins.toString().replace(finalTag,'v'+final))]],rc,final,'v'+rc),/forbidden differences/);
  for(const separator of [' \u2014 ',' \u2013 ',' '])assert.throws(()=>check([['CHANGELOG.md',Buffer.from(changelog.replaceAll(' - ',separator)),Buffer.from(finalChangelog.replaceAll(' - ',separator))]],rc,final),/forbidden differences/);
  assert.throws(()=>check([['CHANGELOG.md',Buffer.from(changelog),Buffer.from(changelog.replace(rcHeading,'## ['+final+']'))]],rc,final),/forbidden differences/);
  assert.throws(()=>check([['CHANGELOG.md',Buffer.from(changelog),Buffer.from(finalChangelog+'edited released text\n')]],rc,final),/forbidden differences/);
  assert.notDeepEqual(readme,finalReadme);
  assert.notDeepEqual(compatibility,finalCompatibility);
  assert.ok(finalCompatibility.includes('Package: '+final));
  assert.notEqual(changelog,finalChangelog);
  check([['README.md',readme,finalReadme],[compatibilityPath,compatibility,finalCompatibility]],rc,final);
  for(const [path,before,after] of [['README.md',readme,Buffer.from(finalReadme.toString().replaceAll(final,rc))],['README.md',readme,Buffer.from(finalReadme.toString().replaceAll('@agent-blueprint-protocol/verifier@'+final,'@agent-blueprint-protocol/verifier'))],[compatibilityPath,compatibility,Buffer.from(finalCompatibility.toString().replace('| 1.0.x | yes |\n',''))]])assert.throws(()=>check([[path,before,after]],rc,final),/forbidden differences/);
  for(const [path,before,after] of [['README.md',readme,finalReadme],[compatibilityPath,compatibility,finalCompatibility]])assert.throws(()=>check([[path,before,Buffer.concat([after,Buffer.from('extra text')])]],rc,final),/forbidden differences/);
  assert.throws(()=>check([seeded()],rc,final),/forbidden differences/);
  for(const path of ['.github/dependabot.yml','.github/ISSUE_TEMPLATE/bug_report.yml','.github/ISSUE_TEMPLATE/new/form.yml'])assert.equal(promotionRule(path),'repository');
  for(const path of ['.github/workflows/ci.yml','.github/workflows/publish.yml','.github/actions/local/action.yml','.github/CODEOWNERS','.github/dependabot.yaml','.github/ISSUE_TEMPLATE','scripts/check_release_promotion.mjs','github/dependabot.yml'])assert.equal(promotionRule(path),'frozen');
  assert.equal(promotionRule('docs/.github/dependabot.yml'),'version');
  for(const path of ['.github/workflows/ci.yml','.github/actions/local/action.yml'])assert.throws(()=>check([[path,Buffer.from('a'),Buffer.from('b')]],rc,final),/forbidden differences/);
  assert.throws(()=>check([['.github/actions/local/action.yml',null,Buffer.from('runs: {}\n')]],rc,final),/forbidden differences/);
  assert.throws(()=>checkTree([['lib/frozen.ex',Buffer.from(rc)]],rc),/frozen files name candidate/);
  checkTree([['documentation/allowed.md',Buffer.from(rc)]],rc);
  checkTree([['test/old_fixture.exs',Buffer.from('0.9.0-rc.1')]],rc);
  console.log('release promotion: permitted version changes and repository metadata passed; workflow and library changes rejected; seeded library change rejected');
}
try {
  const args=process.argv.slice(2);
  if(args.length===1&&args[0]==='--rules'){
    console.log(JSON.stringify(Object.fromEntries(paths().sort().map(path=>[path,promotionRule(path)]))));
  }
  else if(args.length===1&&args[0]==='--prove-source-rejection'){
    const rc=JSON.parse(readFileSync('package.json')).version;check([seeded()],rc,rc.split('-')[0]);
  }
  else if(args.length===0){selfTest();checkCurrentTree();}
  else {
    if(args.length!==2||!['--check','--check-final'].includes(args[0]))throw Error('release promotion: usage --rules, --check <rc-tag>, or --check-final <version>');
    const tag=args[0]==='--check-final'?latestCandidate(args[1]):args[1];
    const candidate=tag.match(candidateTagPattern);
    if(!candidate)throw Error('release promotion: expected a Hex candidate tag');
    const [,rc,final]=candidate;
    const ref='refs/tags/'+tag;
    const tree=git(['ls-tree','-rz',ref]).toString().split('\0').filter(Boolean).map(x=>{const [entry,path]=x.split('\t');return [path,entry.split(' ')[2]];});
    const baseline=new Map(tree),current=new Set(paths()),changes=[];
    for(const path of new Set([...baseline.keys(),...current])){
      if(promotionRule(path)==='repository')continue;
      const after=current.has(path)&&existsSync(path)?readFileSync(path):null;
      if(after&&hash(after)===baseline.get(path))continue;
      const before=baseline.has(path)?git(['show',ref+':'+path]):null;changes.push([path,before,after]);
    }
    if(JSON.parse(readFileSync('package.json')).version!==final)throw Error('release promotion: candidate tree does not name the final version');
    check(changes,rc,final,tag);console.log('release promotion: candidate differs only in permitted release identity, install pins and repository metadata');
  }
}catch(error){console.error(error.message);process.exitCode=1;}
