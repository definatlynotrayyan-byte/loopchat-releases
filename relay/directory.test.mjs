import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { sign, randomBytes, createHash } from 'node:crypto';
import { LoopDirectory } from './directory.mjs';
import {canonicalHandle,canonicalName} from './names.mjs';
import {transition} from './group_changes.mjs';
import {foregroundMail} from './mail_stream.mjs';

test('Signed live mail uses ordinary one-use RSA proofs, durable storage and revocable foreground scope',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aid=(await(await call(service,alice,'register',{username:'rpc_alice'})).json()).id;
  const bid=(await(await call(service,bob,'register',{username:'rpc_bob'})).json()).id;
  await call(service,alice,'request',{username:'rpc_bob'});
  await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});
  await call(service,alice,'background-token',{token:randomBytes(32).toString('base64url'),channel:'foreground',delivery:'sealed-v1'});
  const scope={account:aid,delivery:'sealed-v1',origin:'https://relay.example',registration:(await service.ctx.storage.get(`foreground:${aid}`)).hash};
  const replies=[],closed=[];
  const socket={deserializeAttachment:()=>scope,send:raw=>replies.push(JSON.parse(raw)),close:(code)=>closed.push(code)};
  const payload={peer:bid,id:randomBytes(18).toString('base64url'),envelope:'a.b.c.d.e',alert:false,retain:true};
  const proof=await envelope(service,alice,'mail-send',payload);
  const frame={kind:'rpc',id:randomBytes(18).toString('base64url'),action:'mail-send',body:proof};
  await service.webSocketMessage(socket,JSON.stringify(frame));
  assert.equal(replies[0].status,200);assert.equal(replies[0].account,aid);
  assert.match(replies[0].nextNonce,/^[A-Za-z0-9_-]{24}$/);
  assert.equal((await service.ctx.storage.get(`mail:${bid}:${payload.id}`)).envelope,payload.envelope);
  await service.webSocketMessage(socket,JSON.stringify(frame));
  assert.equal(replies[1].status,401); // Socket bearer cannot replay a proof.
  const forged=await envelope(service,alice,'mail-send',{...payload,id:randomBytes(18).toString('base64url')});
  forged.signature=forged.signature.replace(/^./,forged.signature[0]==='A'?'B':'A');
  await service.webSocketMessage(socket,JSON.stringify({...frame,body:forged}));
  assert.equal(replies[2].status,401);
  await service.webSocketMessage(socket,JSON.stringify({...frame,action:'unregister'}));
  assert.deepEqual(closed,[1008]);
  await service.webSocketMessage(socket,JSON.stringify({...frame,body:await envelope(service,bob,'mail-send',payload)}));
  assert.deepEqual(closed,[1008,1008]);
  await service.ctx.storage.delete(`foreground:${aid}`);
  await service.webSocketMessage(socket,JSON.stringify({...frame,body:await envelope(service,alice,'mail-send',payload)}));
  assert.deepEqual(closed,[1008,1008,1008]);
  assert.equal(replies.length,3);
});
test('Read-only legacy and background sockets cannot issue signed live RPCs; invalid frames are bounded',async()=>{
  const service=directory(),closed=[];
  const socket={deserializeAttachment:()=>({account:'a'.repeat(64)}),close:code=>closed.push(code)};
  await service.webSocketMessage(socket,'{}');
  await service.webSocketMessage(socket,'x'.repeat(65537));
  await service.webSocketMessage(socket,new ArrayBuffer(65536));
  assert.deepEqual(closed,[1008,1008,1008]);
});

test('Encrypted stream is opt-in, foreground/account scoped and preserves the durable inbox',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aid=(await(await call(service,alice,'register',{username:'stream_alice'})).json()).id;
  const bid=(await(await call(service,bob,'register',{username:'stream_bob'})).json()).id;
  await call(service,alice,'request',{username:'stream_bob'});
  await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});
  const secret=randomBytes(32).toString('base64url');
  assert.equal((await call(service,bob,'background-token',{token:secret,delivery:'sealed-v1'})).status,400);
  assert.equal((await call(service,bob,'background-token',{token:secret,channel:'foreground',delivery:'sealed-v1'})).status,200);
  assert.equal((await service.ctx.storage.get(`foreground:${bid}`)).delivery,'sealed-v1');
  const frames=[];
  service.ctx.getWebSockets=tag=>tag===`event:${bid}`?[{deserializeAttachment:()=>({account:bid,delivery:'sealed-v1'}),send:raw=>frames.push(JSON.parse(raw)),close(){}}]:[];
  const packet=randomBytes(18).toString('base64url'),sealed='a.b.c.d.e';
  assert.equal((await call(service,alice,'mail-send',{peer:bid,id:packet,envelope:sealed,alert:false,retain:true})).status,200);
  assert.equal(frames.length,1);assert.equal(frames[0].kind,'mail');assert.equal(frames[0].account,bid);
  assert.equal(frames[0].mail.from,aid);assert.equal(frames[0].mail.envelope,sealed);
  assert.equal((await service.ctx.storage.get(`mail:${bid}:${packet}`)).envelope,sealed);
  assert.equal((await(await call(service,bob,'mail-fetch',{})).json()).messages[0].id,packet);
  await call(service,bob,'mail-ack',{ids:[packet]});
  assert.equal((await(await call(service,bob,'mail-fetch',{})).json()).messages.length,0);
});
test('Legacy or mismatched socket credentials receive only a hint, never envelope bytes',()=>{
  const account='a'.repeat(64),frames=[];
  const scopes=[undefined,{account:'b'.repeat(64),delivery:'sealed-v1'},{account,delivery:'sealed-v1'}];
  const service={ctx:{getWebSockets:tag=>{
    assert.equal(tag,`event:${account}`);
    return scopes.map(scope=>({deserializeAttachment:()=>scope,send:raw=>frames.push(JSON.parse(raw)),close(){}}));
  }}};
  foregroundMail(service,account,{envelope:'encrypted-only',id:'z'.repeat(24)});
  assert.deepEqual(frames[0],{account});assert.deepEqual(frames[1],{account});
  assert.equal(frames[2].mail.envelope,'encrypted-only');
});

test('Ignored legacy-client prefetches stay bounded without evicting ordinary or other-account challenges',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aliceId=(await(await call(service,alice,'register',{username:'bounded_alice'})).json()).id;
  const bobId=(await(await call(service,bob,'register',{username:'bounded_bob'})).json()).id;
  const proof=await envelope(service,alice,'sync',{});
  const other=service.nextChallenge(bobId,true);
  for(let i=0;i<500;i++)assert.ok(service.nextChallenge(aliceId,true));
  assert.equal([...service.challenges.values()].filter(c=>c.id===aliceId&&c.prefetched).length,8);
  assert.ok(service.challenges.has(proof.nonce));
  assert.ok(service.challenges.has(other));
  assert.equal((await service.fetch(req('sync',proof))).status,200);
  assert.ok(service.challenges.size<16);
});

test('Prefetched authentication challenges stay identity/path bound and one-use, without making committed operations fail at capacity',async()=>{
  const service=directory(),[alice,bob]=identities;
  const registration=await call(service,alice,'register',{username:'nonce_alice'});
  const nonce=registration.headers.get('X-LoopChat-Nonce');
  assert.match(nonce,/^[A-Za-z0-9_-]{24}$/);
  const proof=(who,action,nonce,data={})=>{
    const payload=JSON.stringify(data);
    return {certificate:who.certificate,nonce,payload,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${nonce}\n/v2/directory/${action}\n${payload}`),who.privateKey).toString('base64')};
  };
  const good=proof(alice,'sync',nonce);
  assert.equal((await service.fetch(req('sync',good))).status,200);
  assert.equal((await service.fetch(req('sync',good))).status,401);
  const next=(await call(service,alice,'sync')).headers.get('X-LoopChat-Nonce');
  assert.equal((await service.fetch(req('sync',proof(bob,'sync',next)))).status,401);
  const next2=(await call(service,alice,'sync')).headers.get('X-LoopChat-Nonce');
  assert.equal((await service.fetch(req('resolve',proof(alice,'sync',next2)))).status,401);
  const reserved=await envelope(service,alice,'sync',{});
  while(service.challenges.size<2048)service.challenges.set(randomBytes(18).toString('base64url'),{id:'x',until:Date.now()+120000});
  const full=await service.fetch(req('sync',reserved));
  assert.equal(full.status,200);
  assert.equal(service.challenges.size,2048);
});

test('Missing legacy groups, removed members and deleted groups have distinct states; owner can delete with older peers',async()=>{
  const service=directory(),[owner,peer]=identities;
  const ownerId=(await(await call(service,owner,'register',{username:'legacy_owner',capabilities:['groups-v1','groups-v2']})).json()).id;
  const peerId=(await(await call(service,peer,'register',{username:'legacy_peer',capabilities:['groups-v1']})).json()).id;
  const id=randomBytes(18).toString('base64url');
  assert.equal((await call(service,owner,'group-get',{id})).status,404);
  await call(service,owner,'request',{username:'legacy_peer'});
  await call(service,peer,'decide',{id:(await(await call(service,peer,'sync')).json()).requests[0].id,decision:'accept'});
  assert.equal((await call(service,owner,'group-set',{id,owner:ownerId,members:[ownerId,peerId],admins:[],revision:1})).status,200);
  assert.equal((await call(service,peer,'group-change',{id,revision:2,action:'delete'})).status,403);
  assert.equal((await call(service,owner,'group-change',{id,revision:2,action:'remove',member:peerId})).status,426);
  assert.equal((await call(service,owner,'group-change',{id,revision:2,action:'delete'})).status,200);
  assert.equal((await call(service,owner,'group-get',{id})).status,410);
  assert.equal((await call(service,peer,'group-get',{id})).status,410);
  assert.equal((await call(service,owner,'group-set',{id,owner:ownerId,members:[ownerId],admins:[],revision:3})).status,410);
});

test('Group @here snapshots foreground presence once, preserves it on retries and rejects direct-message forgery',async()=>{
  const service=directory(),[owner,peer]=identities;
  const a=(await(await call(service,owner,'register',{username:'here_owner',capabilities:['groups-v1','groups-v2']})).json()).id;
  const b=(await(await call(service,peer,'register',{username:'here_peer',capabilities:['groups-v1','groups-v2']})).json()).id;
  await call(service,owner,'request',{username:'here_peer'});
  await call(service,peer,'decide',{id:(await(await call(service,peer,'sync')).json()).requests[0].id,decision:'accept'});
  const group=randomBytes(18).toString('base64url');
  assert.equal((await call(service,owner,'group-set',{id:group,owner:a,members:[a,b],admins:[],revision:1})).status,200);
  let connected=true;
  service.ctx.getWebSockets=tag=>connected&&tag===`event:${b}`?[{readyState:1,send(){}}]:[];
  const payload={id:randomBytes(18).toString('base64url'),peer:b,envelope:'a.b.c.d.e',alert:false,retain:true,chat:group,group,groupRevision:1,here:true};
  assert.equal((await call(service,owner,'mail-send',payload)).status,200);
  assert.equal((await service.ctx.storage.get(`mail:${b}:${payload.id}`)).here,true);
  connected=false;
  assert.equal((await call(service,owner,'mail-send',payload)).status,200);
  assert.equal((await service.ctx.storage.get(`mail:${b}:${payload.id}`)).here,true);
  const offline={...payload,id:randomBytes(18).toString('base64url')};
  assert.equal((await call(service,owner,'mail-send',offline)).status,200);
  assert.equal((await service.ctx.storage.get(`mail:${b}:${offline.id}`)).here,false);
  const forged={...offline,id:randomBytes(18).toString('base64url')};delete forged.group;delete forged.groupRevision;delete forged.chat;
  assert.equal((await call(service,owner,'mail-send',forged)).status,400);
});

test('New call-alert capabilities are signed, bounded, opt-in and cannot grant foreground mailbox authority',async()=>{
  const service=directory(),[who]=identities;
  const id=(await(await call(service,who,'register',{username:'alert_caps'})).json()).id;
  service.push={secret:true};
  const token='synthetic_push_token_123456789';
  assert.equal((await call(service,who,'push-token',{token,platform:'android',preferences:{callAlerts:true}})).status,200);
  assert.equal((await service.ctx.storage.get(`push:${id}`)).callAlerts,true);
  assert.equal((await call(service,who,'push-token',{token})).status,200);
  assert.equal((await service.ctx.storage.get(`push:${id}`)).callAlerts,undefined);
  assert.equal((await call(service,who,'push-token',{token,preferences:{callAlerts:true,extra:'denied'}})).status,400);
  const background=randomBytes(32).toString('base64url');
  assert.equal((await call(service,who,'background-token',{token:background,callAlerts:true})).status,200);
  const registration=await service.ctx.storage.get(`background:${id}`);
  assert.equal(registration.callAlerts,true);assert.equal(registration.token,undefined);assert.equal(registration.delivery,undefined);
  assert.equal((await call(service,who,'background-token',{token:background,channel:'foreground',callAlerts:true})).status,400);
  assert.equal((await call(service,who,'background-token',{token:background,callAlerts:true,delivery:'sealed-v1'})).status,400);
});

test('V0255 identity normalization rejects reserved/mixed-script names and atomically prevents collisions',async()=>{
  assert.equal(canonicalHandle('  @Ａlex '),'alex');
  for(const name of ['admin','@system','rаyyan','a b'])assert.throws(()=>canonicalHandle(name));
  assert.equal(canonicalName('  José   Smith ').key,canonicalName('JOSE SMITH').key);
  assert.throws(()=>canonicalName('Аdmin'));assert.throws(()=>canonicalName('LoopChat'));
  const service=directory(),[alice,bob]=identities;
  const created=await Promise.all([call(service,alice,'register',{username:'SameName'}),call(service,bob,'register',{username:'samename'})]);
  assert.deepEqual(created.map(r=>r.status),[200,409]);
  await call(service,bob,'register',{username:'second_name'});
  const claimed=await Promise.all([call(service,alice,'identity-set',{displayName:'José Smith'}),call(service,bob,'identity-set',{displayName:'JOSE SMITH'})]);
  assert.deepEqual(claimed.map(r=>r.status),[200,409]);
  await call(service,alice,'identity-set',{displayName:'New Name'});
  assert.equal((await call(service,bob,'identity-set',{displayName:'JOSE SMITH'})).status,200);
});

test('Legacy name migration keeps identities/history, resolves canonical collisions and cannot be undone by stale registration',async()=>{
  const service=directory(),[alice,bob]=identities;
  for(const [who,name] of [[alice,'old_alice'],[bob,'old_bob']])await call(service,who,'register',{username:name});
  for(const name of ['old_alice','old_bob']){
    const row=await service.ctx.storage.get(`user:${name}`);
    await service.ctx.storage.delete(`display:${row.displayKey}`);
    delete row.displayKey;delete row.displayName;
    await service.ctx.storage.put(`user:${name}`,row);
  }
  const migrated=await Promise.all([
    call(service,alice,'register',{username:'old_alice',displayName:'José Smith'}),
    call(service,bob,'register',{username:'old_bob',displayName:'JOSE SMITH'}),
  ]);
  const [a,b]=await Promise.all(migrated.map(r=>r.json()));
  assert.equal(a.displayName,'José Smith');assert.equal(a.displayNameReview,false);
  assert.equal(b.displayNameReview,true);assert.notEqual(canonicalName(b.displayName).key,'jose smith');
  const preserved=await service.ctx.storage.get('user:old_bob');
  assert.equal(preserved.id,b.id);assert.equal(preserved.legacyDisplayName,'JOSE SMITH');
  assert.equal((await(await call(service,bob,'register',{username:'old_bob',displayName:'Old backup label'})).json()).displayName,b.displayName);
  assert.equal((await call(service,bob,'identity-set',{displayName:'José Smith'})).status,409);
  assert.equal((await call(service,bob,'identity-set',{displayName:'A New Name'})).status,200);
  assert.equal((await(await call(service,bob,'register',{username:'old_bob'})).json()).displayNameReview,false);
});

test('V0255 group transitions enforce owner/admin boundaries, stale revisions and explicit ownership transfer',()=>{
  const [owner,admin,member,other]=['a','b','c','d'].map(c=>c.repeat(64));
  let group={id:'g'.repeat(24),owner,members:[owner,admin,member,other],admins:[admin],revision:1};
  const action=(actor,name,target)=>transition(group,actor,{id:group.id,revision:group.revision+1,action:name,member:target});
  for(const [actor,name,target] of [[member,'remove',admin],[admin,'remove',owner],[admin,'promote',member],[admin,'transfer',member],[member,'delete',undefined]])assert.throws(()=>action(actor,name,target));
  assert.throws(()=>action(admin,'ban',member));
  group=action(admin,'remove',member);assert.equal(group.members.includes(member),false);assert.deepEqual(group.banned,[]);
  assert.throws(()=>transition(group,owner,{id:group.id,revision:2,action:'promote',member:other}));
  group=action(owner,'transfer',other);assert.equal(group.owner,other);
  group=action(owner,'leave',undefined);assert.equal(group.members.includes(owner),false);
  group=action(other,'delete',undefined);assert.equal(group.deleted,true);
});

test('V0255 REAL RSA: revoked member cannot fetch queued group mail or change membership; retries survive restart',async()=>{
  let service=directory();const [alice,bob,charlie]=identities,ids=[];
  for(const [person,username]of[[alice,'mod_alice'],[bob,'mod_bob'],[charlie,'mod_charlie']])ids.push((await(await call(service,person,'register',{username,capabilities:['groups-v1','groups-v2']})).json()).id);
  for(const person of [bob,charlie]){const username=person===bob?'mod_bob':'mod_charlie';await call(service,alice,'request',{username});const incoming=(await(await call(service,person,'sync')).json()).requests[0];await call(service,person,'decide',{id:incoming.id,decision:'accept'});}
  const id='q'.repeat(24),roster={id,owner:ids[0],members:ids,admins:[ids[1]],revision:1};
  assert.equal((await call(service,alice,'group-set',roster)).status,200);
  const packet=randomBytes(18).toString('base64url');
  assert.equal((await call(service,alice,'mail-send',{peer:ids[2],id:packet,group:id,groupRevision:1,envelope:'a.b.c.d.e',alert:false})).status,200);
  const removal={id,revision:2,action:'remove',member:ids[2]};
  assert.equal((await call(service,bob,'group-change',removal)).status,200);
  service=new LoopDirectory(service.ctx);
  assert.equal((await call(service,bob,'group-change',removal)).status,200);
  assert.equal((await call(service,charlie,'group-get',{id})).status,403);
  assert.equal((await(await call(service,charlie,'mail-fetch',{})).json()).messages.length,0);
  assert.equal((await call(service,charlie,'group-change',{id,revision:3,action:'delete'})).status,403);
  assert.equal((await call(service,bob,'group-change',{id,revision:3,action:'promote',member:ids[1]})).status,403);
  assert.equal((await call(service,alice,'group-set',{...roster,revision:3})).status,200);
  assert.equal((await call(service,charlie,'group-get',{id})).status,200);
});

test('V0255 outgoing cancellation is sender-only, idempotent and cannot cancel accepted friendships',async()=>{
  const service=directory(),[alice,bob]=identities;
  await call(service,alice,'register',{username:'cancel_alice'});await call(service,bob,'register',{username:'cancel_bob'});
  await call(service,alice,'request',{username:'cancel_bob'});
  const request=(await(await call(service,alice,'sync')).json()).requests[0];
  assert.equal((await call(service,bob,'cancel-request',{id:request.id})).status,403);
  assert.equal((await call(service,alice,'cancel-request',{id:request.id})).status,200);
  assert.equal((await call(service,alice,'cancel-request',{id:request.id})).status,200);
  assert.equal((await(await call(service,bob,'sync')).json()).requests.length,0);
});

test('V0255 opt-in inbox batching preserves legacy limits, bounds memory and acknowledges multiple saved packets atomically',async()=>{
  const service=directory(),[alice,bob]=identities;
  await call(service,alice,'register',{username:'batch_alice'});
  const id=(await(await call(service,bob,'register',{username:'batch_bob'})).json()).id;
  await call(service,alice,'request',{username:'batch_bob'});await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});
  for(let i=0;i<9;i++)assert.equal((await call(service,alice,'mail-send',{peer:id,id:randomBytes(18).toString('base64url'),envelope:'a.b.c.d.e',alert:false,retain:true})).status,200);
  assert.equal((await(await call(service,bob,'mail-fetch')).json()).messages.length,2);
  const batch=(await(await call(service,bob,'mail-fetch',{batch:8})).json()).messages;
  assert.equal(batch.length,8);
  assert.equal((await call(service,bob,'mail-ack',{ids:batch.map(row=>row.id)})).status,200);
  assert.equal((await(await call(service,bob,'mail-fetch',{batch:8})).json()).messages.length,1);
  assert.equal((await call(service,bob,'mail-fetch',{batch:9})).status,400);
});

test('V0255 injected account-cleanup storage failure rolls back username, identity and display-name ownership',async()=>{
  const service=directory(),alice=identities[0];
  const id=(await(await call(service,alice,'register',{username:'atomic_delete'})).json()).id;
  const original=service.ctx.storage.delete;
  service.ctx.storage.delete=async function(key){if(key===`identity:${id}`)throw Error('Injected disk failure');return original.call(this,key);};
  assert.equal((await call(service,alice,'unregister')).status,503);
  service.ctx.storage.delete=original;
  assert.equal((await service.ctx.storage.get('user:atomic_delete')).id,id);
  assert.equal(await service.ctx.storage.get(`identity:${id}`),'atomic_delete');
  assert.equal(await service.ctx.storage.get('display:atomic_delete'),id);
  assert.equal((await call(service,alice,'sync')).status,200);
});

test('V0255 signed logout revokes notifications without deleting account; a replay cannot revoke a later registration',async()=>{
  const service=directory(),person=identities[0];await call(service,person,'register',{username:'logout_user'});
  const id=(await(await call(service,person,'register',{username:'logout_user'})).json()).id;
  const payload=JSON.stringify({identity:id,decision:'logout',audience:'https://relay.example',nonce:randomBytes(18).toString('base64url')});
  const body={certificate:person.certificate,payload,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory logout v1\n/v2/directory/session-logout\n${payload}`),person.privateKey).toString('base64')};
  await service.ctx.storage.put({[`push:${id}`]:{token:'synthetic'},[`background:${id}`]:{hash:'synthetic'}});
  assert.equal((await service.fetch(req('session-logout',{...body,payload:payload.replace('logout','delete')}))).status,401);
  assert.equal((await service.fetch(req('session-logout',body))).status,200);
  assert.equal(await service.ctx.storage.get(`push:${id}`),undefined);assert.equal(await service.ctx.storage.get(`background:${id}`),undefined);
  await service.ctx.storage.put(`push:${id}`,{token:'new synthetic'});
  assert.equal((await service.fetch(req('session-logout',body))).status,200);
  assert.equal((await service.ctx.storage.get(`push:${id}`)).token,'new synthetic');
  assert.equal((await call(service,person,'sync')).status,200);
});

test('V0255 SIMULATED slow file object: unrelated authenticated requests continue while file I/O is held',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aid=(await(await call(service,alice,'register',{username:'slow_alice'})).json()).id;
  const bid=(await(await call(service,bob,'register',{username:'slow_bob'})).json()).id;
  const file=randomBytes(18).toString('base64url');await service.ctx.storage.put(`file-owner:${file}`,bid);
  let started,release;
  const entered=new Promise(resolve=>started=resolve),held=new Promise(resolve=>release=resolve);
  service.env.FILES={getByName:()=>({fetch:async()=>{started();await held;return Response.json({ok:true});}})};
  const pending=call(service,alice,'file-get',{id:file,index:0});
  await entered;
  let timer;
  try{
    const response=await Promise.race([call(service,bob,'sync'),new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('Directory blocked behind file I/O')),2000);})]);
    assert.equal(response.status,200);assert.equal((await response.json()).username,'slow_bob');
  }finally{clearTimeout(timer);release();}
  assert.equal((await pending).status,200);
});

const identities = JSON.parse(readFileSync(new URL('../.tools/directory-test-identities.json', import.meta.url)));
function directory() {
  const data = new Map(); let queue = Promise.resolve(), alarm = null;
  const ctx = { storage: {
    async get(key) { return structuredClone(data.get(key)); },
    async put(key, value) { for (const [k,v] of typeof key === 'string' ? [[key,value]] : Object.entries(key)) data.set(k, structuredClone(v)); },
    async delete(key) { data.delete(key); },
    async getAlarm() { return alarm; },
    async setAlarm(time) { alarm=time; },
    async list({prefix='',end,limit=1000}={}) {
      return new Map([...data].filter(([key])=>key.startsWith(prefix) && (!end || key<end)).sort(([a],[b])=>a.localeCompare(b)).slice(0,limit));
    },
    async transaction(action) {
      const backup = structuredClone(data);
      try { return await action(this); }
      catch (error) { data.clear(); for (const [key,value] of backup) data.set(key,value); throw error; }
    },
  }, blockConcurrencyWhile(action) { const job = queue.then(action); queue = job.catch(()=>{}); return job; } };
  return new LoopDirectory(ctx);
}

test('Signed Apple registration validates preferences, keeps tokens private and passes APNs options to delivery', async()=>{
  const service=directory(),[alice,bob]=identities,sent=[],jobs=[];
  service.push={secret:true,async send(...args){sent.push(args);return true;}};
  service.ctx.waitUntil=job=>jobs.push(job);
  await call(service,alice,'register',{username:'apple_alice'});
  const bobId=(await(await call(service,bob,'register',{username:'apple_bob'})).json()).id;
  const prefs={enabled:true,doNotDisturb:false,sound:false,incomingCalls:true,muted:[]};
  assert.equal((await call(service,bob,'push-token',{token:'synthetic_apple_token_123456',platform:'other',preferences:prefs})).status,400);
  assert.equal((await call(service,bob,'push-token',{token:'synthetic_apple_token_123456',platform:'apple',preferences:{}})).status,400);
  assert.equal((await call(service,bob,'push-token',{token:'synthetic_apple_token_123456',platform:'apple',preferences:prefs})).status,200);
  const saved=await service.ctx.storage.get(`push:${bobId}`);
  assert.equal(saved.platform,'apple');assert.deepEqual(saved.preferences,prefs);
  assert.equal(JSON.stringify(await(await call(service,bob,'sync')).json()).includes('synthetic_apple_token'),false);
  await call(service,alice,'request',{username:'apple_bob'});
  const incoming=(await(await call(service,bob,'sync')).json()).requests[0];
  await call(service,bob,'decide',{id:incoming.id,decision:'accept'});
  assert.equal((await call(service,alice,'notify',{peer:bobId})).status,200);
  await Promise.all(jobs);
  assert.equal(sent.length,1);
  assert.equal(sent[0][4].platform,'apple');assert.deepEqual(sent[0][4].preferences,prefs);
  assert.equal((await call(service,bob,'push-token',{token:null,platform:'apple'})).status,200);
  assert.equal(await service.ctx.storage.get(`push:${bobId}`),undefined);
});

test('SIMULATED FCM / REAL RSA: hints require accepted friendship, tokens stay private and delete removes registration', async()=>{
  const service=directory(),[alice,bob,attacker]=identities, sent=[], jobs=[];
  service.push={secret:true,async send(...args){sent.push(args);return true;}};
  service.ctx.waitUntil=job=>jobs.push(job);
  for (const [who,username] of [[alice,'push_alice'],[bob,'push_bob'],[attacker,'push_attacker']]) assert.equal((await call(service,who,'register',{username})).status,200);
  const bobId=(await (await call(service,bob,'register',{username:'push_bob'})).json()).id;
  const aliceId=(await (await call(service,alice,'register',{username:'push_alice'})).json()).id;
  assert.equal((await call(service,bob,'push-token',{token:'synthetic_notification_token_123456'})).status,200);
  assert.equal((await call(service,attacker,'notify',{peer:bobId})).status,403);
  assert.equal((await call(service,alice,'request',{username:'push_bob'})).status,200);
  assert.equal((await call(service,alice,'notify',{peer:bobId})).status,403);
  const incoming=(await (await call(service,bob,'sync')).json()).requests[0];
  assert.equal((await call(service,bob,'decide',{id:incoming.id,decision:'accept'})).status,200);
  assert.deepEqual(await (await call(service,alice,'notify',{peer:bobId})).json(),{queued:true});
  await Promise.all(jobs);
  assert.deepEqual(sent,[['synthetic_notification_token_123456',bobId,aliceId,undefined,{}]]);
  assert.deepEqual(await (await call(service,alice,'notify',{peer:bobId})).json(),{queued:false});
  assert.equal(JSON.stringify(await (await call(service,alice,'sync')).json()).includes('synthetic_notification_token'),false);
  assert.equal((await call(service,bob,'unregister')).status,200);
  assert.equal(await service.ctx.storage.get(`push:${bobId}`),undefined);
});
const req = (action, body) => new Request(`https://relay.example/v2/directory/${action}`, { method:'POST', body:JSON.stringify(body), headers:{'Content-Type':'application/json'} });
test('Account backups: authenticated ownership, atomic replacement, resume, wrong password token, restart and deletion',async()=>{
  let service=directory(); const [alice,bob]=identities;
  await call(service,alice,'register',{username:'backup_alice'});await call(service,bob,'register',{username:'backup_bob'});
  const token='a'.repeat(64),blob=Buffer.alloc(70000,37);
  const record={v:4,username:'local_alice',createdAt:1,passwordProtected:true,kdf:'argon2id-19MiB-t2-p1',salt:Buffer.alloc(16).toString('base64'),wrapped:Buffer.alloc(100).toString('base64')};
  const upload={id:randomBytes(18).toString('base64url'),bytes:blob.length,hash:createHash('sha256').update(blob).digest('hex'),authHash:createHash('sha256').update(token).digest('hex'),record};
  assert.equal((await service.fetch(req('account-login',{username:'backup_alice',token}))).status,404);
  assert.equal((await call(service,alice,'account-open',{...upload,record:{...record,passwordProtected:false,deviceCredentials:'secret'}})).status,400);
  assert.equal((await call(service,alice,'account-open',upload)).status,200);
  assert.equal((await call(service,bob,'account-put',{id:upload.id,index:0,data:blob.subarray(0,65536).toString('base64')})).status,404);
  await call(service,alice,'account-put',{id:upload.id,index:0,data:blob.subarray(0,65536).toString('base64')});
  assert.equal((await call(service,alice,'account-commit',{id:upload.id})).status,409);
  service=new LoopDirectory(service.ctx);
  assert.equal((await(await call(service,alice,'account-open',upload)).json()).next,1);
  await call(service,alice,'account-put',{id:upload.id,index:1,data:blob.subarray(65536).toString('base64')});
  assert.equal((await call(service,alice,'account-commit',{id:upload.id})).status,200);
  assert.equal((await service.fetch(req('account-login',{username:'backup_alice',token:'b'.repeat(64)}))).status,401);
  const recovered=await service.fetch(req('account-login',{username:'backup_alice',token}));
  assert.equal(recovered.headers.get('Cache-Control'),'no-store');assert.deepEqual((await recovered.json()).record,record);
  assert.equal((await call(service,bob,'account-get',{})).status,404);
  const replacement={...upload,id:randomBytes(18).toString('base64url')};
  await call(service,alice,'account-open',replacement);
  assert.equal((await(await call(service,alice,'account-get')).json()).id,upload.id);
  for(let i=0;i<2;i++)await call(service,alice,'account-put',{id:replacement.id,index:i,data:blob.subarray(i*65536,(i+1)*65536).toString('base64')});
  const transaction=service.ctx.storage.transaction;service.ctx.storage.transaction=async()=>{throw new Error('disk failure');};
  assert.equal((await call(service,alice,'account-commit',{id:replacement.id})).status,503);
  service.ctx.storage.transaction=transaction;
  assert.equal((await(await call(service,alice,'account-get')).json()).id,upload.id);
  await call(service,alice,'account-commit',{id:replacement.id});
  assert.equal(await service.ctx.storage.get('account-bytes'),blob.length);
  await call(service,alice,'unregister');
  assert.equal(await service.ctx.storage.get('account-bytes'),0);
  assert.equal((await service.ctx.storage.list({prefix:'account-part:'})).size,0);
});
test('Removing and blocking accepted friends affects both sides and requires new acceptance after unblock',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aid=(await(await call(service,alice,'register',{username:'contact_alice'})).json()).id;
  const bid=(await(await call(service,bob,'register',{username:'contact_bob'})).json()).id;
  async function friends(){await call(service,alice,'request',{username:'contact_bob'});await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});}
  await friends();
  assert.equal((await call(service,alice,'contact',{peer:bid,action:'remove'})).status,200);
  for(const person of [alice,bob])assert.equal((await(await call(service,person,'sync')).json()).requests.length,0);
  assert.equal((await call(service,alice,'mail-send',{peer:bid,id:randomBytes(18).toString('base64url'),envelope:'a.b.c.d.e',alert:false})).status,403);
  await friends();
  await call(service,alice,'contact',{peer:bid,action:'block'});
  assert.equal((await call(service,bob,'request',{username:'contact_alice'})).status,404);
  await call(service,alice,'contact',{peer:bid,action:'unblock'});
  assert.equal((await(await call(service,alice,'sync')).json()).requests.length,0);
  await friends();
  assert.equal((await(await call(service,alice,'sync')).json()).requests[0].identity,bid);
  assert.equal((await call(service,alice,'contact',{peer:aid,action:'remove'})).status,400);
});
test('Production directory exposes no temporary administrative reset endpoint',async()=>{const service=directory();service.env.ACCOUNT_RESET_TOKEN='x'.repeat(44);assert.equal((await service.fetch(req('owner-reset',{username:'sampleuser',action:'delete'}))).status,400);});

test('V025 REAL authentication / SIMULATED storage: offline encrypted profiles resume and commit atomically without chat mail',async()=>{
  let service=directory();const [alice,bob,outsider]=identities;
  const ids=[];
  for(const [who,username] of [[alice,'profile_alice'],[bob,'profile_bob'],[outsider,'profile_outsider']]){
    ids.push((await(await call(service,who,'register',{username})).json()).id);
  }
  const peer=ids[1],cipher='a'.repeat(40000)+'.b.c.d.e';
  const upload={peer,id:randomBytes(18).toString('base64url'),version:1,bytes:cipher.length,hash:createHash('sha256').update(cipher).digest('hex')};
  assert.equal((await call(service,alice,'profile-open',upload)).status,403);
  await call(service,alice,'request',{username:'profile_bob'});
  await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});
  assert.deepEqual(await(await call(service,alice,'profile-open',upload)).json(),{next:0,complete:false});
  assert.equal((await call(service,alice,'profile-commit',upload)).status,409);
  assert.equal((await call(service,outsider,'profile-put',{...upload,index:0,data:cipher.slice(0,32768)})).status,403);
  assert.equal((await call(service,alice,'profile-put',{...upload,index:1,data:cipher.slice(32768)})).status,400);
  assert.equal((await call(service,alice,'profile-put',{...upload,index:0,data:cipher.slice(0,32768)})).status,200);
  assert.equal((await call(service,alice,'profile-put',{...upload,index:0,data:'x'.repeat(32768)})).status,409);
  service=new LoopDirectory(service.ctx);
  assert.deepEqual(await(await call(service,alice,'profile-open',upload)).json(),{next:1,complete:false});
  assert.equal((await call(service,bob,'profile-get',{peer:ids[0]})).status,404);
  assert.equal((await call(service,alice,'profile-put',{...upload,index:1,data:cipher.slice(32768)})).status,200);
  assert.equal((await call(service,alice,'profile-commit',upload)).status,200);
  service=new LoopDirectory(service.ctx);
  const head=await call(service,bob,'profile-get',{peer:ids[0]});
  assert.equal(head.headers.get('Cache-Control'),'no-store');assert.equal((await head.json()).hash,upload.hash);
  let actual='';for(let index=0;index<2;index++)actual+=(await(await call(service,bob,'profile-get',{peer:ids[0],id:upload.id,index})).json()).data;
  assert.equal(actual,cipher);
  assert.deepEqual((await(await call(service,bob,'mail-fetch')).json()).messages,[]);
  assert.deepEqual(await(await call(service,alice,'profile-open',upload)).json(),{next:2,complete:true});
  const replacement={...upload,id:randomBytes(18).toString('base64url'),version:2,bytes:5,hash:createHash('sha256').update('a.b.c').digest('hex')};
  await call(service,alice,'profile-open',replacement);
  await call(service,alice,'profile-put',{...replacement,index:0,data:'a.b.c'});
  const originalTransaction=service.ctx.storage.transaction;
  service.ctx.storage.transaction=async()=>{throw new Error('Synthetic storage failure');};
  assert.equal((await call(service,alice,'profile-commit',replacement)).status,503);
  service.ctx.storage.transaction=originalTransaction;
  assert.equal((await(await call(service,bob,'profile-get',{peer:ids[0]})).json()).id,upload.id);
  await call(service,alice,'profile-commit',replacement);
  assert.equal((await(await call(service,bob,'profile-get',{peer:ids[0]})).json()).id,replacement.id);
  assert.equal(await service.ctx.storage.get('profile-bytes'),5);
  assert.equal(await service.ctx.storage.get(`profile-part:${ids[0]}:${peer}:${upload.id}:0`),undefined);
  assert.equal((await call(service,alice,'profile-open',{...upload,id:randomBytes(18).toString('base64url')})).status,409);
  assert.equal((await call(service,alice,'profile-open',{...replacement,id:randomBytes(18).toString('base64url'),version:3,bytes:16*1024*1024+1})).status,400);
  await service.ctx.storage.put('profile-bytes',128*1024*1024);
  assert.equal((await call(service,alice,'profile-open',{...replacement,id:randomBytes(18).toString('base64url'),version:3})).status,507);
  await service.ctx.storage.put('profile-bytes',5);
  await call(service,bob,'unregister');
  assert.equal(await service.ctx.storage.get('profile-bytes'),0);
  assert.equal((await call(service,alice,'profile-get',{peer})).status,404);
  assert.equal((await service.ctx.storage.list({prefix:'profile-part:'})).size,0);
});
test('V022 REAL signatures / SIMULATED restart: atomic server sequence and durable acknowledgement history prevent replay alerts',async()=>{
  let service=directory(); const [alice,bob]=identities;
  await call(service,alice,'register',{username:'v022_alice'});
  const bobId=(await (await call(service,bob,'register',{username:'v022_bob'})).json()).id;
  await call(service,alice,'request',{username:'v022_bob'});
  const incoming=(await (await call(service,bob,'sync')).json()).requests[0];
  await call(service,bob,'decide',{id:incoming.id,decision:'accept'});
  const packet={id:randomBytes(18).toString('base64url'),peer:bobId,envelope:'a.b.c.d.e',alert:true};
  const transaction=service.ctx.storage.transaction;
  service.ctx.storage.transaction=async()=>{throw new Error('Synthetic durable commit failure');};
  assert.equal((await call(service,alice,'mail-send',packet)).status,503);
  assert.equal(await service.ctx.storage.get(`mail:${bobId}:${packet.id}`),undefined);
  assert.equal(await service.ctx.storage.get(`mail-sequence:${bobId}`),undefined);
  service.ctx.storage.transaction=transaction;
  const accepted=await (await call(service,alice,'mail-send',packet)).json();
  assert.equal(accepted.sequence,1); assert.ok(accepted.receivedAt > 0);
  service=new LoopDirectory(service.ctx);
  assert.deepEqual(await (await call(service,alice,'mail-send',packet)).json(),accepted);
  const next={...packet,id:randomBytes(18).toString('base64url')};
  assert.equal((await (await call(service,alice,'mail-send',next)).json()).sequence,2);
  assert.deepEqual((await (await call(service,bob,'mail-fetch')).json()).messages.map(r=>r.sequence),[1,2]);
  await call(service,bob,'mail-ack',{ids:[packet.id]});
  service=new LoopDirectory(service.ctx);
  assert.deepEqual(await (await call(service,alice,'mail-send',packet)).json(),accepted);
  assert.deepEqual((await (await call(service,bob,'mail-fetch')).json()).messages.map(r=>r.id),[next.id]);
  assert.equal((await call(service,alice,'mail-send',{...packet,envelope:'f.b.c.d.e'})).status,409);
  assert.equal(JSON.stringify(await service.ctx.storage.get(`mail-history:${bobId}:${packet.id}`)).includes('a.b.c.d.e'),false);
  const media={...packet,id:randomBytes(18).toString('base64url'),kind:'media'};
  const mediaAcceptance=await (await call(service,alice,'mail-send',media)).json();
  await call(service,bob,'mail-ack',{ids:[media.id]});
  // Resealed, already consumed fragments never resurrect an inbox or alert.
  assert.deepEqual(await (await call(service,alice,'mail-send',{...media,envelope:'f.b.c.d.e'})).json(),mediaAcceptance);
  assert.deepEqual((await (await call(service,bob,'mail-fetch',{media:true})).json()).messages,[]);
  assert.equal((await call(service,alice,'mail-send',{...media,kind:undefined,envelope:'f.b.c.d.e'})).status,409);

  await call(service,bob,'unregister');
  assert.equal(await service.ctx.storage.get(`mail-history:${bobId}:${packet.id}`),undefined);
});
test('SIMULATED storage / REAL signatures: attachment quota reserves text capacity and legacy fetch cannot discard new fragments',async()=>{
  const service=directory(),[alice,bob]=identities;
  await call(service,alice,'register',{username:'media_alice'});
  const bobId=(await (await call(service,bob,'register',{username:'media_bob'})).json()).id;
  await call(service,alice,'request',{username:'media_bob'});
  const incoming=(await (await call(service,bob,'sync')).json()).requests[0];
  await call(service,bob,'decide',{id:incoming.id,decision:'accept'});
  const media=[];
  for(let i=0;i<256;i++) {
    const packet={id:randomBytes(18).toString('base64url'),peer:bobId,envelope:'a.b.c.d.e',alert:i===0,kind:'media'};
    assert.equal((await call(service,alice,'mail-send',packet)).status,200);
    media.push(packet.id);
  }
  assert.equal((await call(service,alice,'mail-send',{id:randomBytes(18).toString('base64url'),peer:bobId,envelope:'a.b.c.d.e',alert:false,kind:'media'})).status,429);
  const text={id:randomBytes(18).toString('base64url'),peer:bobId,envelope:'a.b.c.d.e',alert:true};
  assert.equal((await call(service,alice,'mail-send',text)).status,200);
  const legacy=await (await call(service,bob,'mail-fetch')).json();
  assert.deepEqual(legacy.messages.map(row=>row.id),[text.id]);
  assert.equal(legacy.mediaQueue,1);
  const upgraded=await (await call(service,bob,'mail-fetch',{media:true})).json();
  assert.deepEqual(upgraded.messages.map(row=>row.id),media.slice(0,2));
});
test('SIMULATED durable storage / REAL authentication: closed-recipient mailbox survives restart, recipient-only ack, collision rejection and timed expiry',async()=>{
  let service=directory(); const [alice,bob,attacker]=identities;
  for (const [who,username] of [[alice,'mail_alice'],[bob,'mail_bob'],[attacker,'mail_attacker']]) await call(service,who,'register',{username});
  const aliceId=(await (await call(service,alice,'register',{username:'mail_alice'})).json()).id;
  const bobId=(await (await call(service,bob,'register',{username:'mail_bob'})).json()).id;
  const packet={id:randomBytes(18).toString('base64url'),peer:bobId,envelope:'a.b.c.d.e',alert:true};
  assert.equal((await call(service,alice,'mail-send',packet)).status,403);
  await call(service,alice,'request',{username:'mail_bob'});
  const incoming=(await (await call(service,bob,'sync')).json()).requests[0];
  await call(service,bob,'decide',{id:incoming.id,decision:'accept'});
  assert.equal((await call(service,attacker,'mail-send',packet)).status,403);
  assert.equal((await call(service,alice,'mail-send',packet)).status,200);
  assert.equal((await call(service,alice,'mail-send',packet)).status,200);
  assert.equal((await call(service,alice,'mail-send',{...packet,envelope:'f.b.c.d.e'})).status,409);
  service=new LoopDirectory(service.ctx);
  assert.deepEqual((await (await call(service,alice,'mail-fetch')).json()).messages,[]);
  assert.equal((await call(service,alice,'mail-ack',{ids:[packet.id]})).status,200);
  let rows=(await (await call(service,bob,'mail-fetch')).json()).messages;
  assert.equal(rows.length,1); assert.equal(rows[0].from,aliceId); assert.equal(rows[0].envelope,packet.envelope);
  assert.equal((await call(service,bob,'mail-ack',{ids:[packet.id]})).status,200);
  assert.equal((await (await call(service,bob,'mail-fetch')).json()).messages.length,0);
  await call(service,alice,'mail-send',packet);
  const clock=Date.now;
  try { Date.now=()=>clock()+8*86400000; await service.alarm(); }
  finally { Date.now=clock; }
  assert.equal(await service.ctx.storage.get(`mail:${bobId}:${packet.id}`),undefined);
  assert.equal((await service.ctx.storage.list({prefix:'mail-expiry:'})).size,0);
  assert.equal((await (await call(service,bob,'mail-fetch')).json()).messages.length,0);
});
test('SIMULATED alerts / REAL authentication: background token is hashed, account-bound, revocable and cannot send messages',async()=>{
  const service=directory(),[alice,bob]=identities;
  await call(service,alice,'register',{username:'alert_alice'}); await call(service,bob,'register',{username:'alert_bob'});
  const aliceId=(await (await call(service,alice,'register',{username:'alert_alice'})).json()).id;
  const bobId=(await (await call(service,bob,'register',{username:'alert_bob'})).json()).id;
  const secret=randomBytes(32).toString('base64url');
  assert.equal((await call(service,alice,'background-token',{token:secret})).status,200);
  assert.equal(JSON.stringify(await service.ctx.storage.get(`background:${aliceId}`)).includes(secret),false);
  const connect=(id,token)=>service.fetch(new Request(`https://relay.example/v2/directory/alerts/${id}`,{headers:{Upgrade:'websocket',Authorization:`Bearer ${token}`}}));
  assert.equal((await connect(bobId,secret)).status,401);
  assert.equal((await connect(aliceId,randomBytes(32).toString('base64url'))).status,401);
  assert.equal((await service.fetch(req('mail-fetch',{certificate:alice.certificate,nonce:secret,payload:'{}',signature:secret}))).status,401);
  await call(service,alice,'background-token',{token:null});
  assert.equal((await connect(aliceId,secret)).status,401);
});

test('Foreground hints are separately scoped; message and receipt wakeups never turn into background notification spam',async()=>{
  const service=directory(),[alice,bob]=identities;
  const aliceId=(await(await call(service,alice,'register',{username:'event_alice'})).json()).id;
  const bobId=(await(await call(service,bob,'register',{username:'event_bob'})).json()).id;
  await call(service,alice,'request',{username:'event_bob'});
  await call(service,bob,'decide',{id:(await(await call(service,bob,'sync')).json()).requests[0].id,decision:'accept'});
  const background=randomBytes(32).toString('base64url'),foreground=randomBytes(32).toString('base64url');
  await call(service,bob,'background-token',{token:background});
  await call(service,bob,'background-token',{token:foreground,channel:'foreground'});
  assert.equal((await service.ctx.storage.get(`background:${bobId}`)).hash,createHash('sha256').update(background).digest('hex'));
  assert.equal((await service.ctx.storage.get(`foreground:${bobId}`)).hash,createHash('sha256').update(foreground).digest('hex'));
  assert.equal((await call(service,bob,'background-token',{token:foreground,channel:'other'})).status,400);
  const sent=[],socket=tag=>({send:value=>sent.push([tag,JSON.parse(value)]),close:()=>{}});
  service.ctx.getWebSockets=tag=>[socket(tag)];
  const packet=alert=>({peer:bobId,id:randomBytes(18).toString('base64url'),envelope:'a.b.c.d.e',alert});
  assert.equal((await call(service,alice,'mail-send',packet(false))).status,200);
  assert.deepEqual(sent,[[`event:${bobId}`,{account:bobId}]]);
  sent.length=0;
  assert.equal((await call(service,alice,'mail-send',packet(true))).status,200);
  assert.deepEqual(sent.map(value=>value[0]),[`event:${bobId}`,`alert:${bobId}`]);
  assert.equal(sent[1][1].actor,aliceId);
  const connect=(route,secret)=>service.fetch(new Request(`https://relay.example/v2/directory/${route}/${bobId}`,{headers:{Upgrade:'websocket',Authorization:`Bearer ${secret}`}}));
  assert.equal((await connect('events',background)).status,401);
  assert.equal((await connect('alerts',foreground)).status,401);
  await call(service,bob,'background-token',{token:null,channel:'foreground'});
  assert.equal((await connect('events',foreground)).status,401);
  assert.ok(await service.ctx.storage.get(`background:${bobId}`));
});
async function envelope(service, who, action, payload) {
  const nonce = (await (await service.fetch(req('challenge',{certificate:who.certificate}))).json()).nonce;
  const encoded = JSON.stringify(payload), path = `/v2/directory/${action}`;
  return { certificate:who.certificate, nonce, payload:encoded, signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${nonce}\n${path}\n${encoded}`),who.privateKey).toString('base64') };
}
const names=new Map();
test('V025 REAL RSA / SIMULATED storage: group-only members exchange durable mail, authorize receipts, reject removed members and preserve DM approval',async()=>{
  const service=directory(),[owner,bob,carol]=identities;
  const ids=[];
  for(const [who,name] of [[owner,'group_owner'],[bob,'group_bob'],[carol,'group_carol']]){
    ids.push((await (await call(service,who,'register',{username:name,capabilities:['groups-v1','files-v1']})).json()).id);
  }
  for(const [who,name] of [[bob,'group_bob'],[carol,'group_carol']]){
    await call(service,owner,'request',{username:name});
    const row=(await (await call(service,who,'sync')).json()).requests[0];
    assert.equal((await call(service,who,'decide',{id:row.id,decision:'accept'})).status,200);
  }
  const group=randomBytes(18).toString('base64url'),authority={id:group,owner:ids[0],members:ids,admins:[ids[1]],revision:1};
  assert.equal((await call(service,owner,'group-set',authority)).status,200);
  const proof=(await (await call(service,carol,'group-get',{id:group})).json()).proof;
  assert.deepEqual(JSON.parse(proof.payload),authority);
  assert.equal((await call(service,bob,'group-set',{...authority,owner:ids[1],admins:[],revision:2})).status,403);
  const mail={id:randomBytes(18).toString('base64url'),peer:ids[2],envelope:'a.b.c.d.e',alert:true,retain:true};
  assert.equal((await call(service,bob,'mail-send',mail)).status,403);
  const accepted=await (await call(service,bob,'mail-send',{...mail,group,groupRevision:1})).json();
  assert.equal(accepted.ok,true);
  const restarted=new LoopDirectory(service.ctx);
  const received=(await (await call(restarted,carol,'mail-fetch')).json()).messages[0];
  assert.equal(received.group,group);assert.equal(received.groupRevision,1);
  await call(restarted,carol,'mail-ack',{ids:[mail.id]});
  const receipt={id:randomBytes(18).toString('base64url'),peer:ids[1],envelope:'a.b.c.d.e',alert:false,receiptFor:mail.id};
  assert.equal((await call(restarted,carol,'mail-send',receipt)).status,200);
  assert.equal((await call(restarted,carol,'mail-send',{...receipt,id:randomBytes(18).toString('base64url'),receiptFor:randomBytes(18).toString('base64url')})).status,403);
  assert.equal((await call(restarted,owner,'group-set',{...authority,members:ids.slice(0,2),revision:2})).status,200);
  assert.equal((await call(restarted,carol,'group-get',{id:group})).status,403);
  assert.equal((await call(restarted,bob,'mail-send',{...mail,id:randomBytes(18).toString('base64url'),group,groupRevision:2})).status,409);
  assert.equal((await (await call(restarted,bob,'mail-status',{id:mail.id,peer:ids[2]})).json()).sequence,accepted.sequence);
  assert.equal((await call(restarted,owner,'unregister')).status,200);
  assert.equal(await restarted.ctx.storage.get(`group:${group}`),undefined);
});
async function call(service, who, action, payload = {}) {
  if (action==='request' && /^[a-z0-9_]{3,24}$/.test(payload.username)) {
    const target=await call(service,who,'resolve',{username:payload.username});
    if (target.status !== 200) return target;
    payload={...payload,identity:(await target.json()).identity,fromUsername:names.get(who.certificate),id:randomBytes(18).toString('base64url')};
  }
  if (action==='decide' && payload.decision==='accept') {
    const rows=(await (await call(service,who,'sync')).json()).requests;
    const row=rows.find(r=>r.id===payload.id);
    payload={...payload,from:row?.identity,to:row?.incoming ? (await (await call(service,who,'register',{username:names.get(who.certificate)})).json()).id : 'wrong-recipient'};
  }
  const response=await service.fetch(req(action, await envelope(service,who,action,payload)));
  if (action==='register' && response.status===200) names.set(who.certificate,payload.username);
  return response;
}

test('SIMULATED STORAGE / REAL RSA: username, durable request, recipient-only acceptance and private routes', async()=>{
  const service = directory(), [alice,bob,attacker] = identities;
  assert.equal((await call(service,alice,'register',{username:'alice'})).status,200);
  assert.equal((await call(service,bob,'register',{username:'bob'})).status,200);
  assert.equal((await call(service,attacker,'register',{username:'alice'})).status,409);
  assert.equal((await call(service,alice,'request',{username:'bob'})).status,200);
  const before = await (await call(service,bob,'sync')).json();
  assert.equal(before.requests[0].status,'pending'); assert.equal(before.requests[0].username,'alice');
  assert.equal(before.requests[0].key,undefined); assert.equal(before.requests[0].room,undefined);
  const id = before.requests[0].id;
  assert.equal((await call(service,alice,'decide',{id,decision:'accept'})).status,404);
  assert.equal((await call(service,bob,'decide',{id,decision:'accept'})).status,200);
  const a = (await (await call(service,alice,'sync')).json()).requests[0];
  const b = (await (await call(service,bob,'sync')).json()).requests[0];
  assert.equal(a.status,'accepted'); assert.equal(a.key,b.key); assert.equal(a.room,b.room);
  assert.equal(a.host,true); assert.equal(b.host,false); assert.notEqual(a.identity,b.identity);
  assert.equal((await call(service,alice,'request',{username:'bob'})).status,200);
  assert.equal((await (await call(service,alice,'sync')).json()).requests.length,1);
});

test('SIMULATED STORAGE / REAL RSA: offline delete-only proof, retries, key revocation and reused username', async()=>{
  let service=directory(); const [alice,bob,replacement]=identities;
  await call(service,alice,'register',{username:'alice'}); await call(service,bob,'register',{username:'bob'});
  await call(service,alice,'request',{username:'bob'});
  const id=(await (await call(service,bob,'register',{username:'bob'})).json()).id;
  const payload=JSON.stringify({identity:id,decision:'delete',audience:'https://relay.example'});
  const proof={certificate:bob.certificate,payload,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory deletion v1\n/v2/directory/delete\n${payload}`),bob.privateKey).toString('base64')};
  service=new LoopDirectory(service.ctx); // No live challenge survives restart.
  const stolen={...proof, signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory deletion v1\n/v2/directory/delete\n${payload}`),replacement.privateKey).toString('base64')};
  assert.equal((await service.fetch(req('delete',stolen))).status,401);
  assert.equal((await service.fetch(req('delete',{...proof,payload:payload.replace(id,'0'.repeat(64))}))).status,401);
  const wrongAudience=JSON.stringify({identity:id,decision:'delete',audience:'https://wrong.example'});
  assert.equal((await service.fetch(req('delete',{...proof,payload:wrongAudience,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory deletion v1\n/v2/directory/delete\n${wrongAudience}`),bob.privateKey).toString('base64')}))).status,400);
  assert.equal((await service.fetch(req('register',proof))).status,401);
  const broken=service.ctx.storage.delete;
  service.ctx.storage.delete=async()=>{throw new Error('Simulated disk failure');};
  assert.equal((await service.fetch(req('delete',proof))).status,503);
  service.ctx.storage.delete=broken;
  assert.equal((await call(service,alice,'resolve',{username:'bob'})).status,200); // Transaction rolled back.
  assert.equal((await service.fetch(req('delete',proof))).status,200);
  assert.equal((await call(service,alice,'request',{username:'bob'})).status,404);
  assert.equal((await (await call(service,alice,'sync')).json()).requests.length,0);
  assert.equal((await call(service,bob,'register',{username:'bob'})).status,410);
  assert.equal((await call(service,replacement,'register',{username:'bob'})).status,200);
  assert.equal((await service.fetch(req('delete',proof))).status,200); // Lost acknowledgement/retry.
  const resolved=await (await call(service,alice,'resolve',{username:'bob'})).json();
  assert.notEqual(resolved.identity,id); // Old proof cannot delete replacement.
});
test('SIMULATED STORAGE / REAL RSA: replay, body/path tampering and stolen public certificate fail closed',async()=>{
  const service=directory(), [alice,,attacker]=identities;
  const proof=await envelope(service,alice,'register',{username:'alice'});
  assert.equal((await service.fetch(req('register',proof))).status,200);
  assert.equal((await service.fetch(req('register',proof))).status,401);
  const altered=await envelope(service,alice,'sync',{}); altered.payload='{"username":"evil"}';
  assert.equal((await service.fetch(req('sync',altered))).status,401);
  const wrongPath=await envelope(service,alice,'sync',{});
  assert.equal((await service.fetch(req('register',wrongPath))).status,401);
  const stolen=await envelope(service,alice,'sync',{});
  stolen.signature=sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${stolen.nonce}\n/v2/directory/sync\n${stolen.payload}`),attacker.privateKey).toString('base64');
  assert.equal((await service.fetch(req('sync',stolen))).status,401);
});
test('SIMULATED STORAGE / REAL RSA: decline/block, malformed input and body bounds',async()=>{
  const service=directory(), [alice,bob]=identities;
  await call(service,alice,'register',{username:'alice'}); await call(service,bob,'register',{username:'bob'});
  await call(service,alice,'request',{username:'bob'});
  let id=(await (await call(service,bob,'sync')).json()).requests[0].id;
  assert.equal((await call(service,bob,'decide',{id,decision:'decline'})).status,200);
  assert.equal((await (await call(service,alice,'sync')).json()).requests.length,0);
  await call(service,alice,'request',{username:'bob'});
  id=(await (await call(service,bob,'sync')).json()).requests[0].id;
  await call(service,bob,'decide',{id,decision:'block'});
  assert.equal((await call(service,alice,'request',{username:'bob'})).status,404);
  assert.equal((await call(service,alice,'request',{username:'bad script <>'})).status,400);
  assert.equal((await service.fetch(req('challenge',{certificate:'bad'}))).status,400);
  assert.equal((await service.fetch(req('challenge',{certificate:'x'.repeat(20000)}))).status,413);
});
test('SIMULATED STORAGE / REAL RSA: directory restart retains requests; unregister removes routes and releases username',async()=>{
  let service=directory(); const [alice,bob,attacker]=identities;
  await call(service,alice,'register',{username:'alice'}); await call(service,bob,'register',{username:'bob'});
  await call(service,alice,'request',{username:'bob'});
  service=new LoopDirectory(service.ctx);
  assert.equal((await (await call(service,bob,'sync')).json()).requests.length,1);
  assert.equal((await call(service,bob,'unregister')).status,200);
  assert.equal((await (await call(service,alice,'sync')).json()).requests.length,0);
  assert.equal((await call(service,attacker,'register',{username:'bob'})).status,200);
});
