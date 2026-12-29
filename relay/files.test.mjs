import {test} from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes,sign} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {LoopFiles,LoopFilePart} from './files.mjs';
import {LoopDirectory} from './directory.mjs';
const identities=JSON.parse(readFileSync(new URL('../.tools/directory-test-identities.json',import.meta.url)));
function context(){
  const rows=new Map(); let jobs=Promise.resolve(),alarm=null;
  return {storage:{async get(k){return structuredClone(rows.get(k));},async put(k,v){for(const [key,value] of typeof k==='string'?[[k,v]]:Object.entries(k))rows.set(key,structuredClone(value));},async delete(k){rows.delete(k);},async deleteAll(){rows.clear();},async getAlarm(){return alarm;},async setAlarm(t){alarm=t;},async deleteAlarm(){alarm=null;},async list({prefix='',end,limit=1000}={}){return new Map([...rows].filter(([k])=>k.startsWith(prefix)&&(!end||k<end)).sort(([a],[b])=>a.localeCompare(b)).slice(0,limit));},async transaction(fn){const backup=structuredClone(rows);try{return await fn(this);}catch(e){rows.clear();for(const [k,v] of backup)rows.set(k,v);throw e;}}},blockConcurrencyWhile(fn){const job=jobs.then(fn);jobs=job.catch(()=>{});return job;}};
}
function fixture(){const ctx=context(), stores=new Map();const env={FILES:{getByName(id){if(!stores.has(id))stores.set(id,new LoopFiles(context()));return stores.get(id);}}};return {ctx,env,stores,service:new LoopDirectory(ctx,env)};}
async function call(service,who,action,data={}){
  const request=(action,body)=>new Request(`https://relay.example/v2/directory/${action}`,{method:'POST',body:JSON.stringify(body)});
  const challenge=await (await service.fetch(request('challenge',{certificate:who.certificate}))).json();
  const payload=JSON.stringify(data),nonce=challenge.nonce;
  return service.fetch(request(action,{certificate:who.certificate,nonce,payload,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${nonce}\n/v2/directory/${action}\n${payload}`),who.privateKey).toString('base64')}));
}
async function friends(service){const[a,b,c]=identities;const aid=(await(await call(service,a,'register',{username:'file_alice',capabilities:['files-v1']})).json()).id;const bid=(await(await call(service,b,'register',{username:'file_bob',capabilities:['files-v1']})).json()).id;await call(service,c,'register',{username:'file_eve'});await call(service,a,'request',{username:'file_bob',identity:bid,fromUsername:'file_alice',id:randomBytes(18).toString('base64url')});const row=(await(await call(service,b,'sync')).json()).requests[0];await call(service,b,'decide',{id:row.id,decision:'accept',from:aid,to:bid});return {a,b,c,aid,bid};}
test('REAL RSA / SIMULATED durable storage: offline file upload, restart/resume, access rules, integrity and commit',async()=>{
  const f=fixture();let service=f.service;const {a,b,c,bid}=await friends(service);
  const id=randomBytes(18).toString('base64url'),head={id,bytes:65537,recipients:[bid]};
  assert.equal((await call(service,c,'file-open',head)).status,403);
  assert.equal((await call(service,a,'file-open',head)).status,200);
  assert.equal((await call(service,a,'file-commit',{id})).status,409);
  const chunk={id,index:0,data:randomBytes(65552).toString('base64')};
  assert.equal((await call(service,b,'file-put',chunk)).status,403);
  assert.equal((await call(service,a,'file-put',chunk)).status,200);
  service=new LoopDirectory(f.ctx,f.env);const store=f.stores.get(id);f.stores.set(id,new LoopFiles(store.ctx));
  assert.equal((await(await call(service,a,'file-open',head)).json()).next,1);
  assert.equal((await call(service,a,'file-put',chunk)).status,200);
  assert.equal((await call(service,a,'file-put',{...chunk,data:randomBytes(65552).toString('base64')})).status,409);
  assert.equal((await call(service,b,'file-get',{id,index:0})).status,409);
  assert.equal((await call(service,a,'file-put',{id,index:1,data:randomBytes(17).toString('base64')})).status,200);
  assert.equal((await call(service,a,'file-commit',{id})).status,200);
  assert.equal((await call(service,a,'file-cancel',{id})).status,409);
  assert.equal((await call(service,c,'file-get',{id,index:0})).status,403);
  const downloaded=await(await call(service,b,'file-get',{id,index:0})).json();assert.equal(downloaded.data,chunk.data);
  const user=await f.ctx.storage.get('user:file_alice');user.blocked.push(bid);await f.ctx.storage.put('user:file_alice',user);
  assert.equal((await call(service,b,'file-get',{id,index:0})).status,404);
});
test('Bounded encrypted batches preserve legacy access, retries, durable checkpoints and download order',async()=>{
  const f=fixture(),{a,b,c,bid}=await friends(f.service),id=randomBytes(18).toString('base64url');
  const head={id,bytes:4*65536+1,recipients:[bid]},chunks=Array.from({length:5},(_,index)=>({index,data:randomBytes(index===4?17:65552).toString('base64')}));
  assert.equal((await(await call(f.service,a,'file-open',head)).json()).batchSize,4);
  assert.equal((await call(f.service,c,'file-put',{id,chunks:chunks.slice(0,4)})).status,403);
  assert.equal((await call(f.service,a,'file-put',{id,chunks})).status,400);
  assert.equal((await call(f.service,a,'file-put',{id,chunks:[chunks[0],chunks[2]]})).status,400);
  assert.equal((await call(f.service,a,'file-put',{id,chunks:[chunks[0],{index:1,data:'invalid'}]})).status,400);
  assert.equal((await(await call(f.service,a,'file-status',{id})).json()).next,0);
  assert.equal((await(await call(f.service,a,'file-put',{id,chunks:chunks.slice(0,4)})).json()).next,4);
  assert.equal((await(await call(f.service,a,'file-put',{id,chunks:chunks.slice(0,4)})).json()).next,4);
  assert.equal((await call(f.service,a,'file-put',{id,chunks:[{...chunks[0],data:randomBytes(65552).toString('base64')}]})).status,409);
  assert.equal((await call(f.service,b,'file-get',{id,index:0,count:4})).status,409);
  f.stores.set(id,new LoopFiles(f.stores.get(id).ctx));
  assert.equal((await(await call(f.service,a,'file-open',head)).json()).next,4);
  // Old clients can finish a batch client's upload and read individual chunks.
  assert.equal((await call(f.service,a,'file-put',{id,...chunks[4]})).status,200);
  assert.equal((await call(f.service,a,'file-commit',{id})).status,200);
  assert.equal((await call(f.service,c,'file-get',{id,index:0,count:4})).status,403);
  assert.deepEqual(await(await call(f.service,b,'file-get',{id,index:0,count:4})).json(),{chunks:chunks.slice(0,4),next:4});
  assert.deepEqual(await(await call(f.service,b,'file-get',{id,index:4,count:4})).json(),{chunks:[chunks[4]],next:5});
  assert.deepEqual(await(await call(f.service,b,'file-get',{id,index:0})).json(),chunks[0]);
  assert.equal((await call(f.service,b,'file-get',{id,index:0,count:5})).status,400);
});
test('A slow attachment body never holds the messaging directory gate',async()=>{
  const f=fixture();let body;
  const stream=new ReadableStream({start(controller){body=controller;}});
  const uploading=f.service.fetch(new Request('https://relay.example/v2/directory/file-put',{method:'POST',body:stream,duplex:'half'}));
  let timer;
  try{
    const health=f.service.fetch(new Request('https://relay.example/v2/directory/health'));
    const response=await Promise.race([health,new Promise(resolve=>{timer=setTimeout(()=>resolve(null),1000);})]);
    assert.equal(response?.status,200,'Text service must be available before the upload finishes');
  }finally{
    clearTimeout(timer);body.enqueue(Buffer.from('{}'));body.close();await uploading;
  }
});
test('Upload body buffers enforce byte/concurrency limits and release failed reads',async()=>{
  const f=fixture(),bodies=[],jobs=[];
  const request=body=>new Request('https://relay.example/v2/directory/file-put',{method:'POST',body,duplex:'half'});
  for(let i=0;i<8;i++)jobs.push(f.service.fetch(request(new ReadableStream({start(controller){bodies.push(controller);}}))));
  try{
    assert.equal(f.service.fileBodyReads,8);
    assert.equal((await f.service.fetch(request('{}'))).status,429);
  }finally{
    for(const body of bodies){body.enqueue(Buffer.from('{}'));body.close();}
    await Promise.all(jobs);
  }
  assert.equal(f.service.fileBodyReads,0);
  assert.equal((await f.service.fetch(request('x'.repeat(400001)))).status,413);
  assert.equal(f.service.fileBodyReads,0);
  assert.equal((await f.service.fetch(request('{}'))).status,400);
});
test('SIMULATED capacity: real host quota, cancellation reclaim and no partial write after failed transaction',async()=>{
  const f=fixture(),{a,bid}=await friends(f.service),id=randomBytes(18).toString('base64url');
  assert.equal((await call(f.service,a,'file-open',{id,bytes:1024*1024*1024,recipients:[bid]})).status,507);
  const other=randomBytes(18).toString('base64url');await call(f.service,a,'file-open',{id:other,bytes:1,recipients:[bid]});
  const store=f.stores.get(other),transaction=store.ctx.storage.transaction;store.ctx.storage.transaction=async()=>{throw new Error('Synthetic failed disk commit');};
  assert.equal((await call(f.service,a,'file-put',{id:other,index:0,data:randomBytes(17).toString('base64')})).status,503);
  assert.equal((await store.ctx.storage.get('manifest')).next,0);store.ctx.storage.transaction=transaction;
  assert.equal((await call(f.service,a,'file-cancel',{id:other})).status,200);
  assert.equal((await f.ctx.storage.get('file-leases'))[other],undefined);
});
test('REAL signed acceptance / SIMULATED time: retained text survives weeks away without the sender running',async()=>{
  const f=fixture(),{a,b,bid}=await friends(f.service);const id=randomBytes(18).toString('base64url');
  assert.equal((await call(f.service,a,'mail-send',{id,peer:bid,envelope:'a.b.c.d.e',alert:false,retain:true})).status,200);
  const clock=Date.now;try{Date.now=()=>clock()+30*86400000;await f.service.alarm();const rows=(await(await call(f.service,b,'mail-fetch',{})).json()).messages;assert.equal(rows[0].id,id);}finally{Date.now=clock;}
});
test('SIMULATED 1 GiB checkpoint / REAL segment writes: crosses SQLite segments and preserves independent coordinator cursor',async()=>{
  const parts=new Map(),env={FILE_PARTS:{getByName(id){if(!parts.has(id))parts.set(id,new LoopFilePart(context()));return parts.get(id);}}};
  const service=new LoopFiles(context(),env),owner='a'.repeat(64),recipient='b'.repeat(64),id=randomBytes(18).toString('base64url');
  await service.handle(owner,'file-open',{id,bytes:1024*1024*1024,recipients:[recipient]});
  const checkpoint=await service.ctx.storage.get('manifest');checkpoint.next=4095;await service.ctx.storage.put('manifest',checkpoint);
  for(const index of [4095,4096]) await service.handle(owner,'file-put',{id,index,data:randomBytes(65552).toString('base64')});
  assert.equal(parts.size,2);assert.equal((await service.ctx.storage.get('manifest')).next,4097);
  assert.equal((await service.ctx.storage.list({prefix:'chunk:'})).size,0);
  assert.equal((await service.handle(owner,'file-status',{id})).complete,false);
});

async function communityFiles(){
  const f=fixture(),[a,b,c]=identities,ids=[];
  for(const [i,p]of identities.entries())ids.push((await(await call(f.service,p,'register',{username:`community_file_${i}`,capabilities:['files-v1','communities-v1','community-media-v1']})).json()).id);
  let server=(await(await call(f.service,a,'community',{op:'create',id:randomBytes(18).toString('base64url'),name:'Media check',public:false,template:'custom'})).json()).server;
  const invite=(await(await call(f.service,a,'community',{op:'invite',server:server.id,revision:server.revision,maxUses:5,expiresIn:3600})).json()).invite;
  assert.equal((await call(f.service,b,'community',{op:'join',invite})).status,200);
  server=(await(await call(f.service,a,'community',{op:'get',server:server.id})).json()).server;
  const channel=Object.keys(server.channels)[0],id=randomBytes(18).toString('base64url'),[aid,bid,cid]=ids;
  const scope={server:server.id,channel,voice:false},data={id,bytes:1,recipients:[bid],community:scope};
  return {...f,a,b,c,aid,bid,cid,server,channel,id,scope,data,invite};
}
test('Community encrypted files need no friendship, remain scoped to original recipients, and revoke immediately on channel removal or message deletion',async()=>{
  const f=await communityFiles(),{a,b,c,aid,bid,server,channel,id}=f;
  assert.equal((await call(f.service,c,'file-open',{...f.data,id:randomBytes(18).toString('base64url')})).status,403);
  assert.equal((await call(f.service,a,'file-open',f.data)).status,200);
  const chunk=randomBytes(17).toString('base64');
  await call(f.service,a,'file-put',{id,index:0,data:chunk});
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,403);
  assert.equal((await call(f.service,a,'file-commit',{id})).status,200);
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,403);
  const message=randomBytes(18).toString('base64url');
  const send={op:'send',server:server.id,channel,revision:server.revision,id:message,attachment:id,voice:false,envelopes:{[aid]:'a.b.c.d.e',[bid]:'a.b.c.d.e'}};
  assert.equal((await call(f.service,a,'community',send)).status,200);
  assert.equal((await(await call(f.service,b,'file-get',{id,index:0})).json()).data,chunk);
  assert.equal((await call(f.service,a,'file-open',{...f.data,recipients:[]})).status,409);
  assert.equal((await call(f.service,a,'file-open',{...f.data,community:{...f.scope,channel:randomBytes(18).toString('base64url')}})).status,403);
  let current=(await(await call(f.service,a,'community',{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{[bid]:{deny:['view']}}})).json()).server;
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,403);
  current=(await(await call(f.service,a,'community',{op:'channel-edit',server:server.id,revision:current.revision,channel,overrides:{}})).json()).server;
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,200);
  assert.equal((await call(f.service,c,'community',{op:'join',invite:f.invite})).status,200);
  current=(await(await call(f.service,a,'community',{op:'get',server:server.id})).json()).server;
  assert.equal((await call(f.service,c,'file-get',{id,index:0})).status,403);
  assert.equal((await call(f.service,a,'community',{...send,id:randomBytes(18).toString('base64url'),revision:current.revision})).status,409);
  assert.equal((await call(f.service,a,'community',{op:'send',server:server.id,channel,revision:current.revision,id:randomBytes(18).toString('base64url'),action:'delete',target:message,envelopes:{[aid]:'a.b.c.d.e',[bid]:'a.b.c.d.e'}})).status,200);
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,403);
});
test('Community download rechecks authorization after file-object I/O; voice uploads and owner-only communities respect permissions',async()=>{
  const f=await communityFiles(),{a,b,aid,bid,server,channel,id}=f;
  assert.equal((await call(f.service,a,'file-open',f.data)).status,200);
  await call(f.service,a,'file-put',{id,index:0,data:randomBytes(17).toString('base64')});
  await call(f.service,a,'file-commit',{id});
  const send={op:'send',server:server.id,channel,revision:server.revision,id:randomBytes(18).toString('base64url'),attachment:id,voice:false,envelopes:{[aid]:'a.b.c.d.e',[bid]:'a.b.c.d.e'}};
  assert.equal((await call(f.service,a,'community',send)).status,200);
  const get=f.env.FILES.getByName.bind(f.env.FILES);let changed=false;
  f.env.FILES.getByName=file=>({fetch:async request=>{
    const data=await request.clone().json(),result=await get(file).fetch(request);
    if(data.action==='file-get'&&!changed){changed=true;assert.equal((await call(f.service,a,'community',{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{[bid]:{deny:['history','voiceMessage']}}})).status,200);}
    return result;
  }});
  assert.equal((await call(f.service,b,'file-get',{id,index:0})).status,403);
  f.env.FILES.getByName=get;
  const fresh=(await(await call(f.service,a,'community',{op:'get',server:server.id})).json()).server;
  await call(f.service,a,'community',{op:'channel-edit',server:server.id,revision:fresh.revision,channel,overrides:{[bid]:{deny:['voiceMessage']}}});
  assert.equal((await call(f.service,b,'file-open',{id:randomBytes(18).toString('base64url'),bytes:1,recipients:[aid],community:{...f.scope,voice:true}})).status,403);
  const solo=(await(await call(f.service,a,'community',{op:'create',id:randomBytes(18).toString('base64url'),name:'Solo',public:false,template:'custom'})).json()).server;
  assert.equal((await call(f.service,a,'file-open',{id:randomBytes(18).toString('base64url'),bytes:1,recipients:[],community:{server:solo.id,channel:Object.keys(solo.channels)[0],voice:false}})).status,200);
});
test('Cancelling an unpublished community upload reclaims committed chunks and prevents any later message binding',async()=>{
  const f=await communityFiles(),{a,aid,bid,server,channel,id}=f;
  assert.equal((await call(f.service,a,'file-open',f.data)).status,200);
  await call(f.service,a,'file-put',{id,index:0,data:randomBytes(17).toString('base64')});
  await call(f.service,a,'file-commit',{id});
  assert.equal((await call(f.service,a,'file-cancel',{id})).status,200);
  assert.equal((await f.ctx.storage.get('file-leases'))[id],undefined);
  assert.equal((await f.stores.get(id).ctx.storage.list()).size,0);
  assert.equal((await call(f.service,a,'community',{op:'send',server:server.id,channel,revision:server.revision,id:randomBytes(18).toString('base64url'),attachment:id,voice:false,envelopes:{[aid]:'a.b.c.d.e',[bid]:'a.b.c.d.e'}})).status,409);
});
