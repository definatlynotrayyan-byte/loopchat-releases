import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {randomBytes,sign} from 'node:crypto';
import {LoopDirectory} from './directory.mjs';
const identities=JSON.parse(readFileSync(new URL('../.tools/directory-test-identities.json',import.meta.url)));
const id=()=>randomBytes(18).toString('base64url');
async function fixture(){
  const data=new Map();let queue=Promise.resolve();
  const storage={
    async get(k){return structuredClone(data.get(k));},async put(k,v){if(typeof k==='object')for(const [a,b]of Object.entries(k))data.set(a,structuredClone(b));else data.set(k,structuredClone(v));},
    async delete(k){for(const name of Array.isArray(k)?k:[k])data.delete(name);},async list({prefix=''}={}){return new Map([...data].filter(([k])=>k.startsWith(prefix)));},
    async transaction(fn){const prior=structuredClone(data);try{return await fn(this);}catch(e){data.clear();for(const [k,v]of prior)data.set(k,v);throw e;}},
  };
  const ctx={storage,blockConcurrencyWhile(fn){const p=queue.then(fn);queue=p.catch(()=>{});return p;},getWebSockets(){return [];},waitUntil(p){p.catch(()=>{});}};
  let directory=new LoopDirectory(ctx);
  const nonces=new Map();
  async function call(index,action,payload){
    const who=identities[index],request=(route,body)=>new Request(`https://relay.example/v2/directory/${route}`,{method:'POST',body:JSON.stringify(body)});
    const nonce=nonces.get(index)??(await(await directory.fetch(request('challenge',{certificate:who.certificate}))).json()).nonce;
    nonces.delete(index);
    const raw=JSON.stringify(payload);
    const result=await directory.fetch(request(action,{certificate:who.certificate,nonce,payload:raw,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${nonce}\n/v2/directory/${action}\n${raw}`),who.privateKey).toString('base64')}));
    const next=result.headers.get('X-LoopChat-Nonce');if(next)nonces.set(index,next);return result;
  }
  const ids=[];
  for(let i=0;i<3;i++){const r=await call(i,'register',{username:`banner_test_${i}`});assert.equal(r.status,200);ids.push((await r.json()).id);}
  async function friends(){
    const requestId=id();
    assert.equal((await call(0,'request',{username:'banner_test_1',identity:ids[1],fromUsername:'banner_test_0',id:requestId})).status,200);
    assert.equal((await call(1,'decide',{id:requestId,decision:'accept',from:ids[0],to:ids[1]})).status,200);
  }
  return {data,ids,call,friends,restart(){directory=new LoopDirectory(ctx);nonces.clear();}};
}

test('Authenticated banner lifecycle stores ciphertext, requires completed activation and friendship, survives restart and respects blocking',async()=>{
  const f=await fixture(),asset=id(),bytes=65536+11;
  assert.equal((await f.call(0,'banner-open',{id:asset,bytes})).status,200);
  assert.equal((await f.call(0,'banner-commit',{id:asset})).status,409);
  const encrypted=[randomBytes(65536+16).toString('base64'),randomBytes(11+16).toString('base64')];
  for(let i=0;i<2;i++)assert.equal((await f.call(0,'banner-put',{id:asset,index:i,data:encrypted[i]})).status,200);
  assert.equal((await f.call(0,'banner-put',{id:asset,index:0,data:encrypted[0]})).status,200);
  assert.equal((await f.call(0,'banner-put',{id:asset,index:0,data:randomBytes(65536+16).toString('base64')})).status,409);
  assert.equal((await f.call(0,'banner-commit',{id:asset})).status,200);
  await f.friends();
  assert.equal((await f.call(1,'banner-get',{owner:f.ids[0],id:asset})).status,404);
  assert.equal((await f.call(0,'banner-activate',{id:asset})).status,200);
  f.restart();
  assert.equal((await f.call(2,'banner-get',{owner:f.ids[0],id:asset})).status,403);
  for(let i=0;i<2;i++){
    const r=await f.call(1,'banner-get',{owner:f.ids[0],id:asset,index:i});assert.equal(r.status,200);assert.equal((await r.json()).data,encrypted[i]);
  }
  assert.equal((await f.call(1,'banner-put',{id:asset,index:0,data:encrypted[0]})).status,404);
  assert.equal((await f.call(0,'contact',{peer:f.ids[1],action:'block'})).status,200);
  assert.equal((await f.call(1,'banner-get',{owner:f.ids[0],id:asset})).status,404);
  assert.equal((await f.call(0,'banner-remove',{id:asset})).status,200);
  assert.equal(f.data.get('banner-bytes'),0);
  assert.equal([...f.data.keys()].filter(k=>k.startsWith('banner-part:')).length,0);
});

test('20 MiB boundary, invalid chunks, quota reservation and failed replacement preserve the current original',async()=>{
  const f=await fixture(),large=id();
  assert.equal((await f.call(0,'banner-open',{id:large,bytes:20*1024*1024})).status,200);
  assert.equal((await f.call(0,'banner-open',{id:id(),bytes:20*1024*1024+1})).status,413);
  assert.equal((await f.call(0,'banner-put',{id:large,index:0,data:'a'.repeat(90000)})).status,400);
  const a=id();assert.equal((await f.call(0,'banner-open',{id:a,bytes:4})).status,200);
  assert.equal(f.data.get('banner-bytes'),20);
  await f.call(0,'banner-put',{id:a,index:0,data:randomBytes(20).toString('base64')});
  await f.call(0,'banner-commit',{id:a});await f.call(0,'banner-activate',{id:a});
  f.data.set('banner-bytes',256*1024*1024);
  assert.equal((await f.call(0,'banner-open',{id:id(),bytes:1})).status,507);
  assert.equal((await f.call(0,'banner-get',{owner:f.ids[0],id:a})).status,200);
});

test('Replacing staged originals and retaining one rollback version remain bounded and recoverable',async()=>{
  const f=await fixture(),versions=[];
  for(let n=0;n<4;n++){
    const asset=id();versions.push(asset);
    await f.call(0,'banner-open',{id:asset,bytes:1});
    await f.call(0,'banner-put',{id:asset,index:0,data:randomBytes(17).toString('base64')});
    await f.call(0,'banner-commit',{id:asset});await f.call(0,'banner-activate',{id:asset});
  }
  assert.equal(f.data.get('banner-bytes'),34);
  assert.equal((await f.call(0,'banner-get',{owner:f.ids[0],id:versions[0]})).status,404);
  assert.equal((await f.call(0,'banner-get',{owner:f.ids[0],id:versions[2]})).status,200);
  assert.equal((await f.call(0,'banner-get',{owner:f.ids[0],id:versions[3]})).status,200);
});
