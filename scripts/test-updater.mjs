import { test } from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,sign} from 'node:crypto';
import {newer,validateManifest} from './intel-updater.mjs';
const {publicKey,privateKey}=generateKeyPairSync('ed25519');
const pem=publicKey.export({type:'spki',format:'pem'});
const manifest={schema:1,version:'0.53.0',platform:'darwin',arch:'x64',asset:'bb-0.53.0-x64.dmg',sha256:'a'.repeat(64),size:42};
const raw=Buffer.from(JSON.stringify(manifest));
const sig=sign(null,raw,privateKey);
test('signature, version and exact Intel artifact',()=>assert.deepEqual(validateManifest(raw,sig,pem,'0.53.0','0.52.1'),manifest));
test('reject modified manifest, wrong key, downgrade, replay and invalid path',()=>{
  assert.throws(()=>validateManifest(Buffer.concat([raw,Buffer.from(' ')]),sig,pem,'0.53.0','0.52.1'));
  assert.throws(()=>validateManifest(raw,sig,generateKeyPairSync('ed25519').publicKey.export({type:'spki',format:'pem'}),'0.53.0','0.52.1'));
  assert.throws(()=>validateManifest(raw,sig,pem,'0.53.0','0.53.1'));
  assert.throws(()=>validateManifest(raw,sig,pem,'0.53.0','0.53.0'));
  for(const changes of [{arch:'arm64'},{asset:'../evil.dmg'},{size:0},{size:2**40},{sha256:'x'}]){
    const bad=Buffer.from(JSON.stringify({...manifest,...changes}));
    assert.throws(()=>validateManifest(bad,sign(null,bad,privateKey),pem,'0.53.0','0.52.1'));
  }
  assert.equal(newer('0.10.0','0.9.9'),true);
  assert.equal(newer('0.1.0-alpha','0.0.0'),false);
});
