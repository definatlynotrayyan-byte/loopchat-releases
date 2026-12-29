import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHmac,randomBytes,sign} from 'node:crypto';
import {LoopDirectory} from './directory.mjs';
import {LiveKitService} from './livekit.mjs';

const identities=JSON.parse(readFileSync(new URL('../.tools/directory-test-identities.json',import.meta.url)));
const short=()=>randomBytes(18).toString('base64url');
const claims=token=>JSON.parse(Buffer.from(token.split('.')[1],'base64url'));
function fixture(){
  const data=new Map(),events=[],jobs=[],rpc=[],cutoffs=new Map();let queue=Promise.resolve(),alarm=null,hold=null;
  const storage={
    async get(k){return structuredClone(data.get(k));},async put(k,v){if(typeof k==='object'){for(const[a,b]of Object.entries(k))data.set(a,structuredClone(b));}else data.set(k,structuredClone(v));},
    async delete(k){data.delete(k);},async getAlarm(){return alarm;},async setAlarm(at){alarm=at;},
    async list({prefix='',start='',end='\uffff',limit=1000}={}){return new Map([...data].filter(([k])=>k.startsWith(prefix)&&k>=start&&k<end).sort(([a],[b])=>a.localeCompare(b)).slice(0,limit).map(([k,v])=>[k,structuredClone(v)]));},
    async transaction(fn){const before=structuredClone(data);try{return await fn(this);}catch(e){data.clear();for(const[k,v]of before)data.set(k,v);throw e;}},
  };
  const ctx={storage,blockConcurrencyWhile(fn){const p=queue.then(fn);queue=p.catch(()=>{});return p;},getWebSockets(tag){return [{deserializeAttachment(){return {callAlerts:true};},send(v){events.push({tag,value:JSON.parse(v)});},close(){}}];},waitUntil(p){jobs.push(p.catch(()=>{}));}};
  const env={LIVEKIT_URL:'wss://fixture.livekit.cloud',LIVEKIT_API_KEY:'local-test-key',LIVEKIT_API_SECRET:randomBytes(32).toString('hex')};
  const directory=new LoopDirectory(ctx,env);
  directory.media.provider=new LiveKitService(env,async(url,options)=>{
    const method=new URL(url).pathname.split('/').at(-1),body=JSON.parse(options.body),token=options.headers.Authorization.split(' ')[1],parts=token.split('.');
    assert.equal(createHmac('sha256',env.LIVEKIT_API_SECRET).update(parts.slice(0,2).join('.')).digest('base64url'),parts[2]);
    const grant=claims(token).video;assert.equal(grant.roomJoin,undefined);
    rpc.push({method,body,grant});
    if(method==='CreateRoom'&&hold)await hold;
    if(method==='RemoveParticipant')cutoffs.set(`${body.room}:${body.identity}`,body.revoke_token_ts);
    return Response.json({});
  });
  return {data,directory,events,rpc,cutoffs,storage,async settle(){await Promise.all(jobs);await directory.media.drain();},hold(p){hold=p;},get alarm(){return alarm;}};
}
async function call(f,actor,payload,route='media'){
  const who=identities[actor],request=(path,body)=>new Request(`https://relay.example/v2/directory/${path}`,{method:'POST',body:JSON.stringify(body)});
  const nonce=(await(await f.directory.fetch(request('challenge',{certificate:who.certificate}))).json()).nonce,raw=JSON.stringify(payload);
  return f.directory.fetch(request(route,{certificate:who.certificate,nonce,payload:raw,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${nonce}\n/v2/directory/${route}\n${raw}`),who.privateKey).toString('base64')}));
}
async function setup(){
  const f=fixture();f.ids=[];
  for(let i=0;i<3;i++){const r=await call(f,i,{username:`call_test_${i}`,capabilities:['communities-v1','groups-v2']},'register');assert.equal(r.status,200);f.ids.push((await r.json()).id);}
  const request=short();
  f.data.set(`request:${request}`,{id:request,from:f.ids[0],to:f.ids[1],status:'accepted'});
  for(const actor of [0,1])f.data.get(`user:call_test_${actor}`).requests.push(request);
  return f;
}
async function success(f,actor,data,route){const r=await call(f,actor,data,route),j=await r.json();assert.equal(r.status,200,JSON.stringify(j));return j;}
async function direct(f){return (await success(f,0,{op:'start',context:{kind:'direct',peer:f.ids[1]}})).call;}

test('REAL RSA/HMAC, SIMULATED SFU: only approved friends receive short room-scoped grants; no admin privileges or private names',async()=>{
  const f=await setup();assert.equal((await call(f,0,{op:'start',context:{kind:'direct',peer:f.ids[2]}})).status,403);
  const c=await direct(f),joined=await success(f,0,{op:'join',call:c.id}),token=claims(joined.token);
  assert.equal(token.sub,f.ids[0]);assert.equal(token.name,undefined);assert.equal(token.video.roomJoin,true);assert.equal(token.video.roomAdmin,undefined);assert.equal(token.video.roomCreate,undefined);assert.equal(token.video.canPublishData,true);assert.equal(token.video.canUpdateOwnMetadata,false);assert.deepEqual(JSON.parse(token.metadata),{v:1,call:c.id,react:true,sound:true});assert.ok(token.exp-token.iat<=45);assert.deepEqual(token.video.canPublishSources,['microphone','camera','screen_share','screen_share_audio']);
  assert.equal((await call(f,2,{op:'join',call:c.id})).status,403);
  assert.equal((await success(f,1,{op:'sync'})).calls[0].incoming,true);
  await success(f,1,{op:'join',call:c.id});
  const beat=await success(f,0,{op:'heartbeat',call:c.id,lease:joined.lease});assert.ok(beat.leaseUntil>Date.now());
  assert.equal((await call(f,0,{op:'heartbeat',call:c.id,lease:'forged'})).status,403);
});

test('Block during a slow SFU request cannot mint a stale token and does not hold the messaging input gate',async()=>{
  const f=await setup(),c=await direct(f);let release;
  f.hold(new Promise(r=>release=r));const pending=call(f,0,{op:'join',call:c.id});
  while(!f.rpc.some(r=>r.method==='CreateRoom'))await new Promise(r=>setTimeout(r,5));
  const before=Date.now();await success(f,1,{peer:f.ids[0],action:'block'},'contact');assert.ok(Date.now()-before<1000);
  release();assert.ok([403,410].includes((await pending).status));await f.settle();
  const removal=f.rpc.find(r=>r.method==='RemoveParticipant');assert.ok(removal);assert.ok(removal.body.revoke_token_ts>=Math.floor(before/1000));
});

test('Soundboard grants are immutable SFU metadata and permission-only changes revoke the old token',async()=>{
  const f=await setup();let server=(await success(f,0,{op:'create',id:short(),name:'Expression tests',description:'',public:true,template:'friends'},'community')).server;
  await success(f,1,{op:'join',server:server.id},'community');
  server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Voice',type:'voice',overrides:{}},'community')).server;
  const c=(await success(f,0,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  const original=await success(f,1,{op:'join',call:c.id});
  assert.deepEqual(JSON.parse(claims(original.token).metadata),{v:1,call:c.id,react:true,sound:true});
  assert.equal(claims(original.token).video.canUpdateOwnMetadata,false);
  server=(await success(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{[f.ids[1]]:{deny:['soundboard']}}},'community')).server;
  await f.settle();
  assert.equal(f.data.get(`media-call:${c.id}`).joined[f.ids[1]],undefined);
  assert.ok(f.cutoffs.has(`${claims(original.token).video.room}:${f.ids[1]}`));
  f.data.set(`media-cutoff:${c.id}:${f.ids[1]}`,0);
  const fresh=await success(f,1,{op:'join',call:c.id});
  assert.deepEqual(JSON.parse(claims(fresh.token).metadata),{v:1,call:c.id,react:true,sound:false});
  assert.equal(claims(fresh.token).video.canPublishData,true);
  assert.deepEqual(fresh.dataCapabilities,JSON.parse(claims(fresh.token).metadata));
});

test('Private voice permission denies room access; live role changes revoke unused tokens with an explicit cutoff',async()=>{
  const f=await setup();let server=(await success(f,0,{op:'create',id:short(),name:'Private calls',description:'',public:true,template:'friends'},'community')).server;
  await success(f,1,{op:'join',server:server.id},'community');
  server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Lounge',type:'voice',overrides:{everyone:{deny:['view']}}},'community')).server;
  assert.equal((await call(f,1,{op:'start',context:{kind:'channel',server:server.id,channel}})).status,403);
  server=(await success(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{[f.ids[1]]:{allow:['view','connect'],deny:['speak','video','screen']},everyone:{deny:['view']}}},'community')).server;
  const c=(await success(f,0,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  const join=await success(f,1,{op:'join',call:c.id});assert.equal(claims(join.token).video.canPublish,false);
  await success(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{everyone:{deny:['view']}}},'community');await f.settle();
  assert.equal((await call(f,1,{op:'join',call:c.id})).status,403);
  assert.equal((await call(f,1,{op:'heartbeat',call:c.id,lease:join.lease})).status,403);
  assert.ok(f.cutoffs.get(`${claims(join.token).video.room}:${f.ids[1]}`)>claims(join.token).nbf);
});

test('Group call leave preserves other participants; removed group member cannot rejoin',async()=>{
  const f=await setup(),group=short();f.data.set(`group:${group}`,{id:group,owner:f.ids[0],members:f.ids,admins:[],banned:[],revision:1,proof:{root:{}}});
  const c=(await success(f,0,{op:'start',context:{kind:'group',group}})).call;
  const leases=[];for(const actor of [0,1,2])leases[actor]=(await success(f,actor,{op:'join',call:c.id})).lease;
  await success(f,1,{op:'leave',call:c.id,lease:leases[1]});await f.settle();
  assert.deepEqual((await success(f,0,{op:'sync'})).calls[0].joined.sort(),[f.ids[0],f.ids[2]].sort());
  await success(f,0,{id:group,revision:2,action:'remove',member:f.ids[2]},'group-change');await f.settle();
  assert.equal((await call(f,2,{op:'join',call:c.id})).status,403);
  assert.equal((await call(f,1,{op:'moderate',call:c.id,member:f.ids[0],action:'mute',enabled:true})).status,403);
});

test('Incoming preferences, genuine missed history, restart persistence and bounded expiry',async()=>{
  const f=await setup();await success(f,1,{op:'preferences',incoming:false,doNotDisturb:false});
  assert.equal((await call(f,0,{op:'start',context:{kind:'direct',peer:f.ids[1]}})).status,403);
  await success(f,1,{op:'preferences',incoming:true,doNotDisturb:false});const c=await direct(f);
  const original=Date.now;try{Date.now=()=>original()+65000;await f.directory.alarm();}finally{Date.now=original;}
  await f.settle();const sync=await success(f,1,{op:'sync'});assert.equal(sync.calls.length,0);assert.equal(sync.recent[0].missed,true);assert.equal(f.data.has(`media-call:${c.id}`),false);
  f.directory=new LoopDirectory(f.directory.ctx,{});assert.equal((await success(f,1,{op:'sync'})).recent[0].id,c.id);
});

test('No credentials means honest unconfigured status and no fake connection',async()=>{
  const f=await setup();f.directory.media.provider=new LiveKitService({});
  assert.equal((await success(f,0,{op:'status'})).configured,false);
  assert.equal((await call(f,0,{op:'start',context:{kind:'direct',peer:f.ids[1]}})).status,503);
  assert.equal(f.rpc.length,0);
});

test('Channel-call hosts get no moderation power from starting a call; role hierarchy and move/mute permissions remain authoritative',async()=>{
  const f=await setup();let server=(await success(f,0,{op:'create',id:short(),name:'Call permissions',description:'Permission test',public:true,template:'gaming'},'community')).server;
  for(const actor of [1,2])await success(f,actor,{op:'join',server:server.id},'community');
  server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short(),role=short();
  server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Lounge',type:'voice'},'community')).server;
  server=(await success(f,0,{op:'role-set',server:server.id,revision:server.revision,role,name:'Voice moderator',position:10,allow:['view','history','connect','speak','mute']},'community')).server;
  server=(await success(f,0,{op:'member-roles',server:server.id,revision:server.revision,member:f.ids[1],roles:[role]},'community')).server;
  const c=(await success(f,2,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  assert.equal((await call(f,2,{op:'moderate',call:c.id,member:f.ids[1],action:'mute',enabled:true})).status,403);
  assert.equal((await call(f,1,{op:'moderate',call:c.id,member:f.ids[0],action:'mute',enabled:true})).status,403);
  assert.equal((await call(f,1,{op:'moderate',call:c.id,member:f.ids[2],action:'disconnect',enabled:true})).status,403);
  await success(f,1,{op:'moderate',call:c.id,member:f.ids[2],action:'mute',enabled:true});
});

test('Call push hints are short-lived and honor per-recipient privacy; message delivery is not a call receipt',async()=>{
  const f=await setup(),hints=[];f.directory.push={secret:true,async send(...args){hints.push(args);return true;}};
  f.data.set(`push:${f.ids[1]}`,{token:'synthetic-token',until:Date.now()+86400000});
  await direct(f);await f.settle();assert.equal(hints.length,1);assert.equal(hints[0][4].kind,'call');assert.ok(hints[0][4].until<=Date.now()+60000);
  assert.equal(f.data.has(`mail-index:${f.ids[1]}`),false);
  await success(f,1,{op:'preferences',incoming:false,doNotDisturb:true});
  assert.equal((await call(f,0,{op:'start',context:{kind:'direct',peer:f.ids[1]}})).status,200); // existing invitation, no duplicate push
  await f.settle();assert.equal(hints.length,1);
});

test('Group ringing reaches all permitted invitees; answer and end cancel only the matching invitation',async()=>{
  const f=await setup(),group=short(),hints=[];
  f.directory.push={secret:true,async send(...args){hints.push(args);return true;}};
  f.data.set(`group:${group}`,{id:group,owner:f.ids[0],members:f.ids,admins:[],banned:[],revision:1,proof:{root:{}}});
  for(const actor of [1,2])f.data.set(`push:${f.ids[actor]}`,{token:`synthetic-${actor}`,until:Date.now()+86400000,callAlerts:true});
  await success(f,2,{op:'preferences',incoming:true,doNotDisturb:true});
  const c=(await success(f,0,{op:'start',context:{kind:'group',group}})).call;
  await f.settle();
  assert.deepEqual(c.invited.sort(),[...f.ids].sort());
  assert.deepEqual(hints.filter(h=>h[4].kind==='call').map(h=>h[1]),[f.ids[1]]);
  const ringing=f.events.filter(e=>e.tag===`alert:${f.ids[1]}`&&e.value.kind==='call');
  assert.equal(ringing.length,1);assert.equal(ringing[0].value.until,c.createdAt+60000);
  assert.equal(f.events.some(e=>e.tag===`alert:${f.ids[2]}`&&e.value.kind==='call'),false);
  await success(f,1,{op:'join',call:c.id});await f.settle();
  assert.equal(hints.some(h=>h[1]===f.ids[1]&&h[4].kind==='call-ended'&&h[4].until===c.createdAt+60000),true);
  assert.equal((await success(f,0,{op:'sync'})).calls[0].ended,false);
  await success(f,0,{op:'end',call:c.id});await f.settle();
  assert.equal(f.events.some(e=>e.tag===`alert:${f.ids[2]}`&&e.value.kind==='call-ended'&&e.value.until===c.createdAt+60000),true);
  for(const hint of hints)assert.equal(hint[2],group);
  assert.equal(f.data.has(`mail-index:${f.ids[1]}`),false);
});

test('Voice-channel limits are permission-controlled, atomically enforced, configurable and never ring the server',async()=>{
  const f=await setup(),hints=[];
  f.directory.push={secret:true,async send(...args){hints.push(args);return true;}};
  let server=(await success(f,0,{op:'create',id:short(),name:'Voice capacity',description:'',public:true,template:'friends'},'community')).server;
  for(const actor of [1,2])await success(f,actor,{op:'join',server:server.id},'community');
  server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();
  server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Lounge',type:'voice',userLimit:1},'community')).server;
  const c=(await success(f,0,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  const joined=await Promise.all([call(f,1,{op:'join',call:c.id}),call(f,2,{op:'join',call:c.id})]);
  assert.deepEqual(joined.map(r=>r.status).sort(),[200,423]);
  const full=joined.find(r=>r.status===423);assert.match((await full.json()).error,/voice channel is full/i);
  assert.equal(Object.keys(f.data.get(`media-call:${c.id}`).joined).length,1);
  assert.equal((await call(f,1,{op:'channel-edit',server:server.id,revision:server.revision,channel,userLimit:4},'community')).status,403);
  const role=short();
  server=(await success(f,0,{op:'role-set',server:server.id,revision:server.revision,role,name:'Channel manager',position:10,allow:['view','manageChannel']},'community')).server;
  server=(await success(f,0,{op:'member-roles',server:server.id,revision:server.revision,member:f.ids[1],roles:[role]},'community')).server;
  server=(await success(f,1,{op:'channel-edit',server:server.id,revision:server.revision,channel,userLimit:4},'community')).server;
  assert.equal(server.channels[channel].userLimit,4);
  const missing=joined[0].status===423?1:2;
  await success(f,missing,{op:'join',call:c.id});
  server=(await success(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,userLimit:0},'community')).server;
  assert.equal(server.channels[channel].userLimit,0);
  await success(f,0,{op:'join',call:c.id});
  assert.equal(Object.keys(f.data.get(`media-call:${c.id}`).joined).length,3);
  for(const bad of [-1,1.5,65,'4'])assert.equal((await call(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,userLimit:bad},'community')).status,400);
  await f.settle();assert.equal(hints.length,0);
  assert.equal(f.events.some(e=>e.tag.startsWith('alert:')&&e.value.kind==='call'),false);
});

test('Legacy notification clients never receive new call-cancellation or background socket call kinds',async()=>{
  const f=await setup(),hints=[];
  f.directory.push={secret:true,async send(...args){hints.push(args);return true;}};
  f.directory.ctx.getWebSockets=tag=>[{send(raw){f.events.push({tag,value:JSON.parse(raw)});},close(){}}];
  f.data.set(`push:${f.ids[1]}`,{token:'synthetic-legacy-token',until:Date.now()+86400000});
  const c=await direct(f);await success(f,1,{op:'join',call:c.id});await f.settle();
  assert.deepEqual(hints.map(h=>h[4].kind),['call']);
  assert.equal(f.events.some(e=>e.tag.startsWith('alert:')),false);
});

test('A delayed leave from an older device cannot disconnect a newer authorization for the same account',async()=>{
  const f=await setup(),c=await direct(f);
  const old=await success(f,0,{op:'join',call:c.id}),current=await success(f,0,{op:'join',call:c.id});
  await success(f,0,{op:'leave',call:c.id,lease:old.lease});
  await success(f,0,{op:'heartbeat',call:c.id,lease:current.lease});
  await success(f,0,{op:'leave',call:c.id});
  await success(f,0,{op:'heartbeat',call:c.id,lease:current.lease});
  await success(f,0,{op:'leave',call:c.id,lease:current.lease});
  assert.equal((await call(f,0,{op:'heartbeat',call:c.id,lease:current.lease})).status,410);
});

test('Worker-style native fetch is called without a service object receiver',async()=>{
  const previous=globalThis.fetch;
  try{
    globalThis.fetch=function(){assert.ok(this===undefined||this===globalThis);return Promise.resolve(Response.json({}));};
    const provider=new LiveKitService({LIVEKIT_URL:'wss://fixture.livekit.cloud',LIVEKIT_API_KEY:'synthetic',LIVEKIT_API_SECRET:randomBytes(32).toString('hex')});
    await provider.create('isolated-test');
  }finally{globalThis.fetch=previous;}
});

test('Call RPC uses workerd-compatible redirect handling and never forwards credentials to redirects',async()=>{
  let requests=0;
  const provider=new LiveKitService({LIVEKIT_URL:'wss://fixture.livekit.cloud',LIVEKIT_API_KEY:'synthetic',LIVEKIT_API_SECRET:randomBytes(32).toString('hex')},async(url,options)=>{
    requests++;assert.equal(options.redirect,'manual');
    return new Response(null,{status:307,headers:{Location:'https://untrusted.example/'}});
  });
  await assert.rejects(provider.create('isolated-test'),e=>e.providerCode==='redirect'&&e.providerStatus===307);
  assert.equal(requests,1);
});

test('A failed revocation in another room cannot block an unrelated authorized call',async()=>{
  const f=await setup(),c=await direct(f),j=await success(f,0,{op:'join',call:c.id});
  f.directory.media.provider.remove=async()=>{throw Object.assign(Error('simulated provider outage'),{status:503});};
  await success(f,0,{op:'leave',call:c.id,lease:j.lease});await f.settle();
  const group=short();f.data.set(`group:${group}`,{id:group,owner:f.ids[2],members:f.ids,admins:[],banned:[],revision:1,proof:{root:{}}});
  const next=(await success(f,2,{op:'start',context:{kind:'group',group}})).call;
  const joined=await success(f,2,{op:'join',call:next.id});assert.equal(claims(joined.token).sub,f.ids[2]);
});

test('Revocation work stays bounded, runs at most two RPCs together and retries failed jobs without starving others',async()=>{
  const f=fixture();let active=0,maximum=0,requests=0;
  for(let i=0;i<12;i++)await f.storage.put(`media-revoke:call:${String(i).padStart(2,'0')}`,{call:'call',room:'isolated',identity:`person-${i}`});
  for(let i=0;i<4;i++)await f.storage.put(`media-close:call-${i}`,{call:`call-${i}`,room:'isolated'});
  f.directory.media.provider.remove=f.directory.media.provider.close=async()=>{
    requests++;maximum=Math.max(maximum,++active);
    try{await new Promise(r=>setTimeout(r,2));throw Object.assign(Error('simulated outage'),{providerCode:'connection'});}finally{active--;}
  };
  await f.directory.media.drain();assert.equal(requests,4);assert.equal(maximum,2);assert.equal(f.directory.media.dirty,true);
  const first=[...f.data].filter(([key,value])=>key.startsWith('media-revoke:')&&value.attempts===1).map(([key])=>key);
  assert.equal(first.length,2);assert.ok(first.every(key=>f.data.get(key).retryAt>Date.now()));
  await f.directory.media.drain();assert.equal(requests,8);
  assert.ok([...f.data].some(([key,value])=>key.startsWith('media-revoke:')&&!first.includes(key)&&value.attempts===1));
  assert.ok(first.every(key=>f.data.get(key).attempts===1));
});

test('A new token is refused if another participant loses access while room creation is in flight',async()=>{
  const f=await setup();let server=(await success(f,0,{op:'create',id:short(),name:'Call race',description:'',public:true,template:'friends'},'community')).server;
  await success(f,1,{op:'join',server:server.id},'community');server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Voice',type:'voice'},'community')).server;
  const c=(await success(f,0,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  await success(f,1,{op:'join',call:c.id});
  let release;f.hold(new Promise(r=>release=r));const before=f.rpc.length,pending=call(f,0,{op:'join',call:c.id});
  while(!f.rpc.slice(before).some(r=>r.method==='CreateRoom'))await new Promise(r=>setTimeout(r,2));
  f.directory.media.provider.remove=async()=>{throw Object.assign(Error('simulated revocation outage'),{providerCode:'connection'});};
  await success(f,0,{op:'channel-edit',server:server.id,revision:server.revision,channel,overrides:{[f.ids[1]]:{deny:['view']}}},'community');
  release();const denied=await pending;assert.equal(denied.status,503);assert.equal((await denied.json()).token,undefined);
  await f.settle();assert.ok(f.data.has(`media-revoke:${c.id}:${f.ids[1]}`));
  assert.equal((await success(f,0,{op:'inspect',context:{kind:'channel',server:server.id,channel}})).securityPending,true);
});

test('Legacy duplicate channel IDs cannot reveal or join a different community call',async()=>{
  const f=await setup();let first=(await success(f,0,{op:'create',id:short(),name:'First',description:'',public:false,template:'custom'},'community')).server;
  const channel=short();first=(await success(f,0,{op:'channel-create',server:first.id,revision:first.revision,channel,name:'Private voice',type:'voice'},'community')).server;
  const original=(await success(f,0,{op:'start',context:{kind:'channel',server:first.id,channel}})).call;
  const legacy=f.data.get(`media-call:${original.id}`);legacy.scope=`channel:${channel}`;
  f.data.delete(`media-scope:channel:${first.id}:${channel}`);f.data.set(`media-scope:channel:${channel}`,original.id);
  let second=(await success(f,1,{op:'create',id:short(),name:'Second',description:'',public:false,template:'custom'},'community')).server;
  // Simulate cached metadata from an older preview, without creating an
  // alias through the now-protected channel-creation API.
  f.data.get(`community:${second.id}`).channels[channel]=structuredClone(first.channels[channel]);
  const next=(await success(f,1,{op:'start',context:{kind:'channel',server:second.id,channel}})).call;
  assert.notEqual(next.id,original.id);assert.equal(next.context.server,second.id);
  assert.deepEqual(next.invited,[f.ids[1]]);
  const preserved=(await success(f,0,{op:'inspect',context:{kind:'channel',server:first.id,channel}})).call;
  assert.equal(preserved.id,original.id);
});

test('Stage audience cannot publish; real hand requests, moderator approval, revocation cutoff and fresh speaker/audience grants stay authenticated',async()=>{
  const f=await setup();let escaped=0;
  const gate=f.directory.ctx.blockConcurrencyWhile.bind(f.directory.ctx);
  f.directory.ctx.blockConcurrencyWhile=fn=>gate(async()=>{try{return await fn();}catch(e){escaped++;throw e;}});
  let server=(await success(f,0,{op:'create',id:short(),name:'Stage',description:'',public:true,template:'friends'},'community')).server;
  for(const who of [1,2])await success(f,who,{op:'join',server:server.id},'community');
  server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Open mic',type:'stage'},'community')).server;
  const c=(await success(f,0,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  assert.equal(c.stage,true);
  await success(f,0,{op:'join',call:c.id});
  const audience=await success(f,1,{op:'join',call:c.id});assert.deepEqual(audience.publishSources,[]);
  assert.equal((await call(f,2,{op:'raise-hand',call:c.id,enabled:true})).status,403);
  await success(f,1,{op:'raise-hand',call:c.id,enabled:true});
  assert.deepEqual((await success(f,0,{op:'sync'})).calls[0].raised,[f.ids[1]]);
  assert.equal((await call(f,1,{op:'moderate',call:c.id,member:f.ids[1],action:'speaker',enabled:true})).status,403);
  const changed=await success(f,0,{op:'moderate',call:c.id,member:f.ids[1],action:'speaker',enabled:true});
  assert.deepEqual(changed.call.raised,[]);
  assert.equal((await call(f,1,{op:'heartbeat',call:c.id,lease:audience.lease})).status,409);
  assert.equal((await call(f,1,{op:'heartbeat',call:c.id,lease:short()})).status,403);
  await f.settle();
  assert.equal((await success(f,1,{op:'sync'})).calls[0].needsRejoin,true);
  assert.equal((await call(f,1,{op:'join',call:c.id})).status,409,'Cutoff must settle before issuing another token');
  const realNow=Date.now;
  let speaker;
  try{Date.now=()=>realNow()+5000;speaker=await success(f,1,{op:'join',call:c.id});}finally{Date.now=realNow;}
  assert.ok(speaker.publishSources.includes('microphone'));assert.equal(speaker.call.needsRejoin,false);
  assert.ok(claims(speaker.token).nbf>f.cutoffs.get(`${claims(speaker.token).video.room}:${f.ids[1]}`));
  assert.equal((await call(f,1,{op:'raise-hand',call:c.id,enabled:true})).status,409);
  await success(f,0,{op:'moderate',call:c.id,member:f.ids[1],action:'speaker',enabled:false});await f.settle();
  assert.equal((await call(f,1,{op:'heartbeat',call:c.id,lease:speaker.lease})).status,409);
  let lowered;
  try{Date.now=()=>realNow()+5000;lowered=await success(f,1,{op:'join',call:c.id});}finally{Date.now=realNow;}
  assert.deepEqual(lowered.publishSources,[]);
  assert.equal(lowered.call.speakers.includes(f.ids[1]),false);
  await success(f,0,{op:'moderate',call:c.id,member:f.ids[1],action:'disconnect',enabled:true});await f.settle();
  assert.equal((await call(f,1,{op:'heartbeat',call:c.id,lease:lowered.lease})).status,403);
  assert.equal((await call(f,1,{op:'join',call:c.id})).status,403);
  assert.equal(escaped,0,'Expected API errors must not escape the Durable Object input gate and reset workerd');
});

test('Starting a channel or group call does not let an ordinary member end it for everyone',async()=>{
  const f=await setup();let server=(await success(f,0,{op:'create',id:short(),name:'Calls',description:'',public:true,template:'friends'},'community')).server;
  await success(f,1,{op:'join',server:server.id},'community');server=(await success(f,0,{op:'get',server:server.id},'community')).server;
  const channel=short();server=(await success(f,0,{op:'channel-create',server:server.id,revision:server.revision,channel,name:'Voice',type:'voice'},'community')).server;
  const c=(await success(f,1,{op:'start',context:{kind:'channel',server:server.id,channel}})).call;
  assert.equal((await call(f,1,{op:'end',call:c.id})).status,403);
  assert.equal((await call(f,1,{op:'raise-hand',call:c.id,enabled:true})).status,400);
  await success(f,0,{op:'end',call:c.id});await f.settle();
  const group=short();f.data.set(`group:${group}`,{id:group,owner:f.ids[0],members:f.ids,admins:[f.ids[1]],banned:[],revision:1,proof:{root:{}}});
  const g=(await success(f,2,{op:'start',context:{kind:'group',group}})).call;
  assert.equal((await call(f,2,{op:'end',call:g.id})).status,403);
  await success(f,1,{op:'end',call:g.id});await f.settle();
});
