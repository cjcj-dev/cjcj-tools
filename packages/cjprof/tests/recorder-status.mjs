import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
import {profileSources} from '../build/products.mjs';

const [prefix, work] = process.argv.slice(2);
const root = fileURLToPath(new URL('..', import.meta.url));
const sdk = JSON.parse(fs.readFileSync(path.join(prefix,'build-facts.json'),'utf8')).sdk;
const product = path.join(work,'recorder-status');
fs.mkdirSync(work,{recursive:true});
const sources = profileSources(root,false).filter(p=>path.basename(p)!=='main.cj');
const env = {...process.env,CANGJIE_HOME:sdk,LD_LIBRARY_PATH:[
  path.join(sdk,'runtime/lib/linux_x86_64_cjnative'),path.join(sdk,'tools/lib'),
  process.env.LD_LIBRARY_PATH??''
].join(':')};
for(const argv of [[path.join(sdk,'bin/cjc'),...sources,path.join(root,'tests/recorder-status.cj'),'-latomic','-lstdc++','-o',product],[product]]){
  const result=spawnSync(argv[0],argv.slice(1),{env,stdio:'inherit'});
  assert.equal(result.status,0,argv[0]+' '+(result.error??result.signal??''));
}
