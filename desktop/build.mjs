import * as toolkit from '@electron/packager';
const packager=toolkit.packager ?? toolkit.default?.packager ?? toolkit.default;
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import {dirname,join} from 'node:path';
import {fileURLToPath} from 'node:url';
process.chdir(dirname(fileURLToPath(import.meta.url)));
const version=JSON.parse(fs.readFileSync('node_modules/electron/package.json')).version;
const [dir]=await packager({
  dir:'app',out:'dist',name:'EdKest Studio',arch:'arm64',platform:'darwin',
  electronVersion:version,appVersion:'0.2.0',buildVersion:'1',appBundleId:'com.edkest.narrator.community',
  overwrite:true,prune:false,asar:true,
  extraResource:['render.py','narrator.py','singing.py','melody.py','requirements.txt','marker-prompt.txt','setup.zsh'].map(f=>join(process.cwd(),'..','engine',f)),
  extendInfo:{NSMicrophoneUsageDescription:'Record a voice sample for local narration on this Mac.'}
});
const appPath=join(dir,'EdKest Studio.app');
execFileSync('/usr/bin/codesign',['--force','--deep','--sign','-',appPath],{stdio:'inherit'});
execFileSync('/usr/bin/codesign',['--verify','--deep',appPath],{stdio:'inherit'});
console.log(appPath);
