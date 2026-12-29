import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {randomBytes,sign,createHash} from 'node:crypto';
import {LoopDirectory} from './directory.mjs';
import {effectiveCommunityPermissions,removeCommunityAccount,collectCommunityGarbage,communityStorageBudget,communityMessageHash,communityEventReminders} from './communities.mjs';
import {collectServerExpressions,expressionStorageBudget} from './server_expressions.mjs';
import {normalizedWord} from './server_words.mjs';

const identities=JSON.parse(readFileSync(new URL('../.tools/directory-test-identities.json',import.meta.url)));
const id=()=>randomBytes(18).toString('base64url');
function service(){
  const data=new Map(),events=[];let queue=Promise.resolve(),alarm=null;
  const storage={
    async get(k){return structuredClone(data.get(k));},async put(k,v){if(typeof k==='object'){for(const [a,b]of Object.entries(k))data.set(a,structuredClone(b));}else data.set(k,structuredClone(v));},
    async delete(k){data.delete(k);},
    async getAlarm(){return alarm;},async setAlarm(value){alarm=value;},
    async list({prefix='',start='',limit=1000}={}){return new Map([...data].filter(([k])=>k.startsWith(prefix)&&k>=start).sort(([a],[b])=>a.localeCompare(b)).slice(0,limit).map(([k,v])=>[k,structuredClone(v)]));},
    async transaction(fn){const before=structuredClone(data);try{return await fn(this);}catch(e){data.clear();for(const [k,v]of before)data.set(k,v);throw e;}},
  };
  const ctx={storage,blockConcurrencyWhile(fn){const p=queue.then(fn);queue=p.catch(()=>{});return p;},getWebSockets(tag){return [{send(value){events.push({tag,value:JSON.parse(value)});},close(){}}];},waitUntil(p){p.catch(()=>{});}};
  return {directory:new LoopDirectory(ctx),events,data};
}
async function call(s,who,payload,route='community'){
  const request=(action,body)=>new Request(`https://relay.example/v2/directory/${action}`,{method:'POST',body:JSON.stringify(body)});
  const c=await (await s.fetch(request('challenge',{certificate:who.certificate}))).json(),raw=JSON.stringify(payload);
  return s.fetch(request(route,{certificate:who.certificate,nonce:c.nonce,payload:raw,signature:sign('RSA-SHA256',Buffer.from(`LoopChat directory v1\n${c.nonce}\n/v2/directory/${route}\n${raw}`),who.privateKey).toString('base64')}));
}
async function setup(){
  const fixture=service(),s=fixture.directory,ids=[];
  for(let i=0;i<3;i++){const r=await call(s,identities[i],{username:`community_test_${i}`,capabilities:['communities-v1','member-dms-v1','moderation-v1']},'register');assert.equal(r.status,200);ids.push((await r.json()).id);}
  const made=await call(s,identities[0],{op:'create',id:id(),name:'Minecraft Squad',description:'A real community',public:true,template:'gaming'});assert.equal(made.status,200);
  let server=(await made.json()).server;
  const command=async(index,op,extra={},expected=200)=>{const response=await call(s,identities[index],{op,server:server.id,...(!['get','channel','messages','receipts','ack','audit'].includes(op)?{revision:server.revision}:{}),...extra});assert.equal(response.status,expected,`${op}: ${await response.clone().text()}`);const body=await response.json();if(body.server&&typeof body.server==='object')server=body.server;else if(body.changedMetadata)server=(await(await call(s,identities[0],{op:'get',server:server.id})).json()).server;return body;};
  const join=async index=>{const r=await call(s,identities[index],{op:'join',server:server.id});assert.equal(r.status,200);server=(await(await call(s,identities[0],{op:'get',server:server.id})).json()).server;};
  return {...fixture,s,ids,get server(){return server;},command,join};
}

test('Server branding requires management permission; valid compact images sync and removals preserve channels',async()=>{
  const f=await setup();await f.join(1);
  const bytes=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=','base64');
  const icon={data:bytes.toString('base64'),sha256:createHash('sha256').update(bytes).digest('hex')};
  await f.command(1,'branding-set',{icon},403);
  const channels=Object.keys(f.server.channels);
  await f.command(0,'branding-set',{icon});
  assert.deepEqual(f.server.branding.icon,icon);
  await f.command(1,'get');assert.deepEqual(f.server.branding.icon,icon);
  const gifBytes=Buffer.from('47494638396101000100800000000000ffffff21f904000a0000002c000000000100010000020244010021f904000a0000002c00000000010001000002024401003b','hex');
  const iconAnimation={data:gifBytes.toString('base64'),sha256:createHash('sha256').update(gifBytes).digest('hex')};
  await f.command(1,'branding-set',{iconAnimation},403);
  await f.command(0,'branding-set',{iconAnimation});
  assert.deepEqual(f.server.brandingAnimations.icon,iconAnimation);
  assert.deepEqual(f.server.branding.icon,icon,'Still image stays compatible with older clients');
  const before=f.server.revision;
  await f.command(0,'branding-set',{icon:{...icon,sha256:'0'.repeat(64)}},400);
  assert.equal(f.server.revision,before);
  await f.command(0,'branding-set',{icon:null});
  assert.equal(f.server.branding.icon,undefined);assert.equal(f.server.brandingAnimations.icon,undefined);assert.deepEqual(Object.keys(f.server.channels),channels);
});

const expressionPng=()=>Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=','base64');
async function uploadExpression(f,who=0,{asset=id(),bytes=expressionPng(),...extra}={}){
  const begin={asset,name:'Saved smile',kind:'emoji',mime:'image/png',bytes:bytes.length,sha256:createHash('sha256').update(bytes).digest('hex'),keywords:['smile'],exportable:true,thumbnail:null,...extra};
  await expressionCommand(f,who,'expression-begin',begin);
  for(let i=0;i<Math.ceil(bytes.length/32768);i++)await expressionCommand(f,who,'expression-put',{asset,index:i,data:bytes.subarray(i*32768,(i+1)*32768).toString('base64')});
  await expressionCommand(f,who,'expression-commit',{asset});return asset;
}
async function expressionCommand(f,who,op,extra={},expected=200){
  const response=await call(f.s,identities[who],{op,server:f.server.id,...extra});
  assert.equal(response.status,expected,`${op}: ${await response.clone().text()}`);return response.json();
}
test('Server expression registry durably verifies bytes; member use and external saves are separately authorized',async()=>{
  const f=await setup();await f.join(1);
  await expressionCommand(f,1,'expression-begin',{},403);
  const asset=await uploadExpression(f);
  const listing=await expressionCommand(f,1,'expression-list');
  assert.equal(listing.canUpload,false);assert.equal(listing.assets[0].id,asset);assert.equal(listing.assets[0].state,'ready');
  const saved=await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'save'});
  assert.equal(saved.data,expressionPng().toString('base64'));
  await expressionCommand(f,0,'expression-edit',{asset,revision:listing.revision,name:'Private smile',keywords:['smile'],exportable:false});
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'save'},403);
  assert.equal((await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'})).asset.name,'Private smile');
  await expressionCommand(f,1,'expression-edit',{asset,revision:listing.revision,name:'Forged',keywords:[],exportable:true},403);
  await expressionCommand(f,1,'expression-delete',{asset},403);
  await f.command(0,'get');await f.command(0,'kick',{member:f.ids[1]});
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'},403);
  await expressionCommand(f,1,'expression-thumbnail',{asset},403);
  await expressionCommand(f,2,'expression-list',{},403);
});
test('Expression role policy cannot grant server administration; role deletion revokes uploads and saves immediately',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const role=id();await f.command(0,'role-set',{role,name:'Artists',position:1,allow:[],deny:[]});
  await f.command(0,'member-roles',{member:f.ids[1],roles:[role]});
  let list=await expressionCommand(f,0,'expression-list');
  await expressionCommand(f,0,'expression-policy',{revision:list.revision,uploadRoles:[role],useRoles:[role],allowSave:false});
  const asset=await uploadExpression(f,1);
  await expressionCommand(f,2,'expression-list',{},403);
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'save'},403);
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'});
  await f.command(0,'get');await f.command(0,'role-delete',{role});
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'},403);
  await expressionCommand(f,1,'expression-begin',{},403);
  await expressionCommand(f,1,'expression-delete',{asset},403);
});
test('Expression chunk retries are idempotent; tampering, MIME mismatch and stale policy updates are rejected',async()=>{
  const f=await setup(),asset=id(),bytes=expressionPng();
  const begin={asset,name:'Retry',kind:'emoji',mime:'image/png',bytes:bytes.length,sha256:createHash('sha256').update(bytes).digest('hex'),keywords:[],exportable:true,thumbnail:null};
  await expressionCommand(f,0,'expression-begin',{...begin,kind:'constructor'},400);
  await expressionCommand(f,0,'expression-policy',{revision:0,uploadRoles:['toString'],useRoles:null,allowSave:true},400);
  await expressionCommand(f,0,'expression-begin',begin);
  await expressionCommand(f,0,'expression-commit',{asset},409);
  const put={asset,index:0,data:bytes.toString('base64')};
  await expressionCommand(f,0,'expression-put',put);await expressionCommand(f,0,'expression-put',put);
  await expressionCommand(f,0,'expression-put',{...put,data:Buffer.alloc(bytes.length).toString('base64')},409);
  await expressionCommand(f,0,'expression-commit',{asset});await expressionCommand(f,0,'expression-commit',{asset});
  const second=id(),wrong=Buffer.from('not a PNG image');
  await expressionCommand(f,0,'expression-begin',{...begin,asset:second,bytes:wrong.length,sha256:createHash('sha256').update(wrong).digest('hex')});
  await expressionCommand(f,0,'expression-put',{asset:second,index:0,data:wrong.toString('base64')});
  await expressionCommand(f,0,'expression-commit',{asset:second},400);
  await expressionCommand(f,0,'expression-policy',{revision:0,uploadRoles:[],useRoles:null,allowSave:true},409);
  await expressionCommand(f,0,'expression-get',{asset,index:0,purpose:'anything'},400);
  await expressionCommand(f,0,'expression-get',{asset,index:1,purpose:'use'},400);
});
test('Deleting a server retires expression bytes; cancelled and expired uploads reclaim physical storage',async()=>{
  const f=await setup(),asset=await uploadExpression(f);
  assert.ok(f.data.get('server-expression-storage')>0);
  await f.command(0,'get');await f.command(0,'delete');
  assert.equal(f.data.has(`server-expression-index:${f.server.id}`),false);
  await collectServerExpressions(f.s.ctx.storage);
  assert.equal(f.data.get('server-expression-storage'),0);
  assert.equal([...f.data.keys()].some(k=>k.startsWith(`server-expression-chunk:${f.server.id}:${asset}:`)),false);
  const g=await setup(),pending=id(),bytes=expressionPng();
  await expressionCommand(g,0,'expression-begin',{asset:pending,name:'Pending',kind:'emoji',mime:'image/png',bytes:bytes.length,sha256:createHash('sha256').update(bytes).digest('hex'),keywords:[],exportable:true,thumbnail:null});
  await collectServerExpressions(g.s.ctx.storage,Date.now()+31*60000);
  assert.equal(g.data.get('server-expression-storage'),0);
  assert.deepEqual(g.data.get(`server-expression-index:${g.server.id}`).assets,{});
});
test('Expression capacity is a byte budget, cannot be bypassed by incomplete or concurrent uploads',async()=>{
  const f=await setup();f.data.set('server-expression-storage',expressionStorageBudget);
  await expressionCommand(f,0,'expression-begin',{asset:id(),name:'Full',kind:'emoji',mime:'image/png',bytes:68,sha256:'0'.repeat(64),keywords:[],exportable:true,thumbnail:null},507);
  assert.equal(f.data.get('server-expression-storage'),expressionStorageBudget);
});
test('Expression chunks do not trigger unrelated call reconciliation; membership mutations still revoke calls',async()=>{
  const f=await setup();await f.join(1);let reconciled=0;
  f.s.media.reconcile=async()=>{reconciled++;};
  const asset=await uploadExpression(f);
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'});
  await expressionCommand(f,1,'expression-thumbnail',{asset});
  assert.equal(reconciled,0);
  await f.command(0,'get');await f.command(0,'kick',{member:f.ids[1]});
  assert.equal(reconciled,1);
});
test('Multipart expression bytes survive restart; rules changes and account deletion revoke registry access',async()=>{
  const f=await setup();await f.join(1);
  const bytes=Buffer.concat([expressionPng(),randomBytes(70000)]),asset=await uploadExpression(f,0,{bytes});
  const rebuilt=new LoopDirectory(f.s.ctx),parts=[];
  for(let i=0;i<3;i++){
    const response=await call(rebuilt,identities[1],{op:'expression-get',server:f.server.id,asset,index:i,purpose:'save'});
    assert.equal(response.status,200);parts.push(Buffer.from((await response.json()).data,'base64'));
  }
  assert.deepEqual(Buffer.concat(parts),bytes);
  await f.command(0,'get');await f.command(0,'edit',{rules:'Please accept these current rules'});
  await expressionCommand(f,1,'expression-list',{},403);
  await f.command(1,'rules-accept',{rulesVersion:f.server.rulesVersion});
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'});
  await removeCommunityAccount(f.s.ctx.storage,f.ids[0]);
  await expressionCommand(f,1,'expression-get',{asset,index:0,purpose:'use'},403);
  await collectServerExpressions(f.s.ctx.storage);
  assert.equal(f.data.get('server-expression-storage'),0);
});

test('Category management enforces permissions; deleting a category preserves channel IDs, settings and member access',async()=>{
  const f=await setup();await f.join(1);
  const category=id(),channel=id();
  await f.command(1,'category-set',{category,name:'Forged category',position:0},403);
  await f.command(0,'category-set',{category,name:'Hanging out',position:2});
  await f.command(0,'channel-create',{channel,name:'photos',type:'forum',category,topic:'Our photos',slowMode:5});
  await f.command(1,'category-delete',{category},403);
  await f.command(1,'channel-edit',{channel,category:null,position:0},403);
  const before=structuredClone(f.server.channels[channel]);
  await f.command(0,'channel-edit',{channel,category:id()},400);
  assert.deepEqual(f.server.channels[channel],before);
  await f.command(0,'category-set',{category,name:'After school',position:0});
  assert.equal(f.server.categories[category].name,'After school');
  await f.command(0,'category-delete',{category});
  assert.deepEqual(f.server.channels[channel],{...before,category:null});
  const member=await f.command(1,'get');
  assert.equal(member.server.channels[channel].id,channel);
  assert.equal(member.server.channels[channel].permissions.includes('history'),true);
  assert.equal(member.server.categories[category],undefined);
});

test('New branding quotas cannot trap the owner of a larger legacy server or block deletion',async()=>{
  const f=await setup();
  f.data.get(`community:${f.server.id}`).legacyPadding='x'.repeat(121*1024);
  const bytes=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=','base64');
  await f.command(0,'branding-set',{icon:{data:bytes.toString('base64'),sha256:createHash('sha256').update(bytes).digest('hex')}},507);
  await f.command(0,'delete');
  assert.equal(f.data.get(`community:${f.server.id}`).deleted,true);
});

test('Servers accept more than 64 members without inheriting the group DM headcount limit',async()=>{
  const f=await setup(),s=f.data.get(`community:${f.server.id}`);
  for(let n=1;n<=70;n++)s.members[n.toString(16).padStart(64,'0')]={roles:[],joinedAt:1,rulesVersion:1,name:`Member ${n}`,username:`member_${n}`};
  await f.join(1);
  assert.equal(Object.keys(f.server.members).length,72);
  assert.ok(f.server.members[f.ids[1]]);
  assert.ok((await f.data.get(`community-user:${f.ids[1]}`)).includes(f.server.id));
});

test('Membership byte-budget rejection rolls back invite usage, indexes and roster',async()=>{
  const f=await setup(),invitation=await f.command(0,'invite',{maxUses:1});
  const s=f.data.get(`community:${f.server.id}`);
  for(let n=1;Buffer.byteLength(JSON.stringify(s.members))<64*1024;n++)s.members[n.toString(16).padStart(64,'0')]={roles:[],joinedAt:1,rulesVersion:1,name:`Member ${n}`,username:`member_${n}`};
  const before=structuredClone(s),inviteBefore=structuredClone(f.data.get(`community-invite:${invitation.invite}`));
  const response=await call(f.s,identities[1],{op:'join',invite:invitation.invite});
  assert.equal(response.status,507);
  assert.deepEqual(f.data.get(`community:${s.id}`),before);
  assert.deepEqual(f.data.get(`community-invite:${invitation.invite}`),inviteBefore);
  assert.equal((f.data.get(`community-user:${f.ids[1]}`)??[]).includes(s.id),false);
});
test('Deleted servers do not permanently consume active capacity; lazy legacy counting preserves tombstones and ownership',async()=>{
  const f=await setup();f.data.set('community-count',512);f.data.delete('community-active-count');
  const retired=id();f.data.set(`community:${retired}`,{id:retired,deleted:true,legacy:'preserved'});
  const newId=id(),created=await call(f.s,identities[0],{op:'create',id:newId,name:'Second server',description:'',public:false,template:'friends'});
  assert.equal(created.status,200);assert.equal(f.data.get('community-active-count'),2);
  assert.equal(f.data.get(`community:${retired}`).legacy,'preserved');assert.equal(f.data.get('community-count'),513);
  await f.command(0,'delete');assert.equal(f.data.get('community-active-count'),1);
  await f.command(0,'delete',{},403);assert.equal(f.data.get('community-active-count'),1);
  await removeCommunityAccount(f.s.ctx.storage,f.ids[0]);assert.equal(f.data.get('community-active-count'),0);
  assert.equal(f.data.get(`community:${newId}`).deleted,true);
});

test('Onboarding choices cannot acquire administrative permissions or hierarchy; recommendations respect private visibility and rules acceptance',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const selected=id(),moderator=id(),protectedRole=id(),privateChannel=id();
  await f.command(0,'role-set',{role:moderator,name:'Moderator',position:10,allow:['kick','manageRole','manageServer'],deny:[]});
  await f.command(0,'role-set',{role:protectedRole,name:'Protected',position:20,allow:[],deny:[]});
  await f.command(0,'role-set',{role:selected,name:'Minecraft',position:999,allow:['view'],deny:[]});
  await f.command(0,'member-roles',{member:f.ids[1],roles:[protectedRole]});
  await f.command(0,'member-roles',{member:f.ids[2],roles:[moderator]});
  await f.command(0,'channel-create',{channel:privateChannel,name:'Minecraft',type:'text',overrides:{everyone:{deny:['view']},[selected]:{allow:['view']}}});
  await f.command(0,'onboarding-set',{recommended:[privateChannel],roles:[moderator]},403);
  await f.command(0,'onboarding-set',{recommended:[privateChannel],roles:[selected]});
  const before=await f.command(2,'get');assert.deepEqual(before.server.onboarding.recommended,[]);
  await f.command(2,'onboarding-choose',{roles:[protectedRole]},403);
  const chosen=await f.command(2,'onboarding-choose',{roles:[selected]});
  assert.ok(chosen.server.members[f.ids[2]].roles.includes(moderator));
  assert.deepEqual(chosen.server.onboarding.recommended,[privateChannel]);
  await f.command(2,'kick',{member:f.ids[1]},403);
  await f.command(2,'member-roles',{member:f.ids[1],roles:[]},403);
  await f.command(2,'onboarding-set',{recommended:[],roles:[]});
  await f.command(2,'kick',{member:f.ids[1]},403);
  await f.command(0,'get');
  await f.command(0,'role-set',{role:selected,name:'Unsafe',position:999,allow:['kick'],deny:[]},403);
  await f.command(0,'channel-edit',{channel:privateChannel,overrides:{[selected]:{allow:['manageChannel']}}},403);
  await f.command(0,'edit',{rules:'Be kind.'});
  await f.command(2,'onboarding-choose',{roles:[]},409);
  const accepted=await f.command(2,'onboarding-choose',{roles:[],rulesVersion:f.server.rulesVersion});
  assert.deepEqual(accepted.server.members[f.ids[2]].roles,[moderator]);
  assert.deepEqual(accepted.server.onboarding.recommended,[]);
});

test('Events enforce private-channel visibility and notify only interested current members; reminders survive restart, reschedule and cancellation',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const channel=Object.keys(f.server.channels)[0],event=id(),start=Date.now()+900000;
  await f.command(0,'channel-edit',{channel,overrides:{[f.ids[2]]:{deny:['view']}}});
  await f.command(1,'event-create',{event,name:'Forged event',channel,startsAt:start},403);
  await f.command(0,'event-create',{event,name:'Minecraft night',description:'Bring snacks',channel,startsAt:start,host:f.ids[0]});
  assert.equal(f.server.events[event].reminded,undefined);
  await f.command(1,'event-rsvp',{event,interested:true});
  const hidden=await f.command(2,'get');assert.deepEqual(hidden.server.events,{});
  await f.command(2,'event-rsvp',{event,interested:true},403);
  f.events.length=0;
  await communityEventReminders(f.s,Date.now()+100000);
  assert.equal(f.events.some(e=>e.tag.startsWith('alert:')),false);
  // Construct a fresh directory over the durable storage before the deadline.
  const restarted=new LoopDirectory(f.s.ctx);
  await communityEventReminders(restarted,Date.now()+301000);
  const alerts=f.events.filter(e=>e.tag.startsWith('alert:'));
  assert.equal(alerts.length,1);assert.equal(alerts[0].tag,`alert:${f.ids[1]}`);
  assert.equal(alerts[0].value.kind,'event');assert.equal(alerts[0].value.until,start);
  f.events.length=0;
  await f.command(1,'event-rsvp',{event,interested:true});
  await communityEventReminders(restarted,Date.now()+301000);
  assert.equal(f.events.some(e=>e.tag.startsWith('alert:')),false);
  await f.command(0,'get');
  await f.command(0,'event-edit',{event,startsAt:Date.now()+3600000});
  assert.equal([...f.data.keys()].filter(k=>k.startsWith('community-event-due:')).length,1);
  await f.command(0,'event-cancel',{event});
  assert.equal([...f.data.keys()].some(k=>k.startsWith('community-event-due:')),false);
  await f.command(1,'event-rsvp',{event,interested:true},409);
  await f.command(0,'get');
  await f.command(0,'event-create',{event:id(),name:'Past time',channel,startsAt:Date.now()-1},400);
});

test('Event reminders recheck revoked access and removed accounts, and deleting the channel removes scheduled work',async()=>{
  const f=await setup();await f.join(1);
  const channel=Object.keys(f.server.channels)[0],event=id();
  await f.command(0,'event-create',{event,name:'Private plans',channel,startsAt:Date.now()+900000});
  await f.command(1,'event-rsvp',{event,interested:true});
  await f.command(0,'get');
  await f.command(0,'channel-edit',{channel,overrides:{[f.ids[1]]:{deny:['view']}}});
  f.events.length=0;
  await communityEventReminders(f.s,Date.now()+301000);
  assert.equal(f.events.some(e=>e.tag.startsWith('alert:')),false);
  await f.command(0,'event-edit',{event,startsAt:Date.now()+3600000});
  await f.command(0,'channel-delete',{channel});
  assert.equal(f.server.events[event],undefined);
  assert.equal([...f.data.keys()].some(k=>k.startsWith('community-event-due:')),false);
});

test('Private threads inherit parent revocation, protect history and lose old membership after a kick/rejoin',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const parent=Object.keys(f.server.channels)[0],source=id(),thread=id();
  const all=Object.fromEntries(f.ids.map(p=>[p,'a.b.c.d.e']));
  await f.command(0,'send',{channel:parent,id:source,envelopes:all});
  await f.command(1,'thread-create',{channel:thread,parent,source,name:'Private plans',private:true,members:[f.ids[0]],tags:[]});
  const hidden=await f.command(2,'get');assert.equal(hidden.server.channels[thread],undefined);
  await f.command(2,'messages',{channel:thread,after:0},403);
  await f.command(2,'thread-follow',{channel:thread,follow:true},403);
  await f.command(0,'get');
  await f.command(0,'send',{channel:thread,id:id(),envelopes:Object.fromEntries(f.ids.slice(0,2).map(p=>[p,'a.b.c.d.e']))});
  await f.command(0,'channel-edit',{channel:parent,overrides:{[f.ids[1]]:{deny:['view']}}});
  await f.command(1,'messages',{channel:thread,after:0},403);
  await f.command(0,'channel-edit',{channel:parent,overrides:{}});
  await f.command(1,'messages',{channel:thread,after:0});
  await f.command(0,'kick',{member:f.ids[1]});await f.join(1);
  assert.equal(f.server.channels[thread].members.includes(f.ids[1]),false);
  await f.command(1,'messages',{channel:thread,after:0},403);
  await f.command(0,'get');await f.command(0,'channel-delete',{channel:parent});
  assert.equal(f.server.channels[thread],undefined);
  await f.command(0,'messages',{channel:thread,after:0},404);
});
test('Forum posts use encrypted thread history, authenticated editing, follow-only alerts and owner/moderator reopen controls',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const forum=id(),post=id();
  await f.command(0,'channel-create',{channel:forum,name:'Projects',type:'forum'});
  await f.command(1,'thread-create',{channel:post,parent:forum,name:'Weekend build',private:false,tags:['Minecraft'],members:[]});
  const all=Object.fromEntries(f.ids.map(p=>[p,'a.b.c.d.e']));
  f.events.length=0;
  await f.command(2,'send',{channel:post,id:id(),envelopes:all});
  assert.equal(f.events.some(e=>e.tag===`alert:${f.ids[0]}`),false);
  assert.equal(f.events.some(e=>e.tag===`alert:${f.ids[1]}`),true);
  await f.command(2,'thread-follow',{channel:post,follow:true});
  await f.command(1,'thread-edit',{channel:post,closed:true});
  await f.command(2,'send',{channel:post,id:id(),envelopes:all},403);
  await f.command(2,'thread-edit',{channel:post,closed:false},403);
  await f.command(1,'thread-edit',{channel:post,closed:false,tags:['Minecraft','Planning']});
  await f.command(2,'send',{channel:post,id:id(),envelopes:all});
  await f.command(2,'thread-create',{channel:id(),parent:post,name:'Nested bypass',private:false,tags:[]},400);
  await f.command(0,'get');await f.command(0,'thread-delete',{channel:post});
  assert.equal(f.server.channels[post],undefined);
});

test('Lost acceptance can be reconciled only by the original author and exact ciphertext, including after access is revoked',async()=>{
  const f=await setup();await f.join(1);
  const channel=Object.keys(f.server.channels)[0],message={channel,id:id(),envelopes:{[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'}};
  const accepted=await f.command(1,'send',message),hash=communityMessageHash(message);
  await f.command(0,'kick',{member:f.ids[1]});
  const query={op:'send-status',server:f.server.id,channel,id:message.id,hash};
  const lookup=async(who,change={})=>{const r=await call(f.s,identities[who],{...query,...change});assert.equal(r.status,200);return r.json();};
  assert.deepEqual(await lookup(1),{accepted:true,sequence:accepted.sequence,receivedAt:accepted.receivedAt});
  assert.deepEqual(await lookup(0),{accepted:false});
  assert.deepEqual(await lookup(2),{accepted:false});
  assert.deepEqual(await lookup(1,{hash:'0'.repeat(64)}),{accepted:false});
  assert.deepEqual(await lookup(1,{server:id()}),{accepted:false});
  await f.command(0,'channel-delete',{channel});
  assert.equal((await lookup(1)).accepted,true);
  await collectCommunityGarbage(f.s.ctx.storage);
  assert.deepEqual(await lookup(1),{accepted:false});
});

test('Host ciphertext budget fails atomically, idempotent retry is free, and deleted channel garbage returns its storage',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0];
  const message={channel,id:id(),envelopes:{[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'}};
  await f.command(0,'send',message);
  const charged=f.data.get('community-storage-bytes');assert.ok(charged>16384);
  await f.command(0,'send',message);assert.equal(f.data.get('community-storage-bytes'),charged);
  f.data.set('community-storage-bytes',communityStorageBudget);
  await f.command(0,'send',{...message,id:id()},507);
  assert.equal(f.data.get(`community-sequence:${channel}`),1);
  f.data.set('community-storage-bytes',charged);
  await f.command(0,'channel-delete',{channel});
  await collectCommunityGarbage(f.s.ctx.storage);
  assert.equal(f.data.get('community-storage-bytes'),0);
  assert.equal([...f.data.keys()].some(k=>k.startsWith(`community-inbox:${f.ids[1]}:${channel}:`)),false);
  assert.equal([...f.data.keys()].some(k=>k.startsWith(`community-message:${channel}:`)),false);
});

test('Encrypted controls enforce authorship, read-only reactions and moderation even across a block',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0],target=id();
  const envelopes={[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'};
  await f.command(1,'send',{channel,id:target,envelopes});
  await f.command(0,'send',{channel,id:id(),action:'edit',target,envelopes},403);
  await f.command(0,'channel-edit',{channel,overrides:{[f.ids[1]]:{deny:['send']}}});
  await f.command(1,'send',{channel,id:id(),envelopes},403);
  const alerts=f.events.filter(e=>e.tag.startsWith('alert:')).length;
  const reaction={channel,id:id(),action:'reaction',target,envelopes};
  await f.command(1,'send',reaction);
  assert.equal(f.events.filter(e=>e.tag.startsWith('alert:')).length,alerts);
  const sequence=f.data.get(`community-sequence:${channel}`);
  await f.command(1,'send',reaction);assert.equal(f.data.get(`community-sequence:${channel}`),sequence);
  await f.command(1,'send',{...reaction,action:'pin'},409);
  await f.command(1,'send',{channel,id:id(),action:'pin',target,envelopes},403);
  f.data.get('user:community_test_1').blocked.push(f.ids[0]);
  const roster=await f.command(0,'channel',{channel,target,action:'delete'});
  assert.deepEqual(Object.keys(roster.recipients).sort(),f.ids.slice(0,2).sort());
  const deletion={channel,id:id(),action:'delete',target,envelopes};
  const used=f.data.get('community-storage-bytes');f.data.set('community-storage-bytes',communityStorageBudget);
  await f.command(0,'send',deletion,507);
  assert.equal(f.data.get(`community-message:${channel}:${target}`).deletedAt,undefined);
  f.data.set('community-storage-bytes',used);await f.command(0,'send',deletion);
  assert.ok(f.data.get(`community-message:${channel}:${target}`).deletedAt);
  const received=await f.command(1,'messages',{channel,after:0});
  const removed=received.messages.find(m=>m.action==='delete');
  assert.equal(removed.target,target);assert.equal(removed.targetAuthor,f.ids[1]);
  await f.command(0,'send',{channel,id:id(),action:'reaction',target,envelopes},410);
});

test('Control fan-out cannot reveal old private history to a later community member',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0],target=id();
  const oldEnvelopes={[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'};
  await f.command(0,'send',{channel,id:target,envelopes:oldEnvelopes});
  await f.join(2);
  const roster=await f.command(0,'channel',{channel,target,action:'edit'});
  assert.deepEqual(Object.keys(roster.recipients).sort(),f.ids.slice(0,2).sort());
  await f.command(2,'channel',{channel,target,action:'edit'},403);
  await f.command(0,'send',{channel,id:id(),action:'edit',target,envelopes:{...oldEnvelopes,[f.ids[2]]:'k.l.m.n.o'}},409);
  const edit={channel,id:id(),action:'edit',target,envelopes:oldEnvelopes};
  await f.command(0,'send',edit);
  await f.command(0,'send',{...edit,action:'delete'},409);
  assert.deepEqual((await f.command(2,'messages',{channel,after:0})).messages,[]);
  await f.command(0,'send',{channel,id:id(),envelopes:{...oldEnvelopes,[f.ids[2]]:'k.l.m.n.o'}});
  assert.equal((await f.command(2,'messages',{channel,after:0})).messages.length,1);
});

test('Channel identifiers cannot alias another server, a legacy preview channel or a deleted channel',async()=>{
  const f=await setup(),original=f.server.id,channel=Object.keys(f.server.channels)[0];
  const made=await call(f.s,identities[1],{op:'create',id:id(),name:'Separate community',description:'',public:true,template:'custom'});
  assert.equal(made.status,200);const other=(await made.json()).server;
  const create=()=>call(f.s,identities[1],{op:'channel-create',server:other.id,revision:other.revision,channel,name:'Cloned identifier',type:'text'});
  assert.equal((await create()).status,409);
  // The exact same safety rule applies to data from earlier previews.
  f.data.delete(`community-channel-owner:${channel}`);
  assert.equal((await create()).status,409);
  await f.command(0,'channel-delete',{channel});await collectCommunityGarbage(f.s.ctx.storage);
  assert.equal((await create()).status,409);
  assert.equal(f.data.get(`community-channel-owner:${channel}`),original);
  assert.equal(f.data.get(`community:${other.id}`).revision,other.revision);
});

test('A legacy alias cannot bypass a private channel revocation or erase its ciphertext during cleanup',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0],message=id();
  await f.command(0,'send',{channel,id:message,envelopes:{[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'}});
  await f.command(0,'channel-edit',{channel,overrides:{[f.ids[1]]:{deny:['view']}}});
  const made=await call(f.s,identities[1],{op:'create',id:id(),name:'Legacy alias',description:'',public:false,template:'custom'});
  assert.equal(made.status,200);const other=(await made.json()).server;
  f.data.get(`community:${other.id}`).channels[channel]=structuredClone(f.server.channels[channel]);
  f.data.delete(`community-channel-owner:${channel}`);
  // Include the old inbox shape, before explicit server/channel fields.
  for(const [key,value]of f.data)if(key.startsWith('community-inbox:')){delete value.server;delete value.channel;}
  const request=op=>call(f.s,identities[1],{op,server:other.id,channel,...(op==='messages'?{after:0}:op==='ack'?{ids:[message],read:true}:{})});
  assert.equal((await request('messages')).status,403);
  assert.equal((await request('ack')).status,403);
  const removed=await call(f.s,identities[1],{op:'channel-delete',server:other.id,revision:other.revision,channel});
  assert.equal(removed.status,200);await collectCommunityGarbage(f.s.ctx.storage);
  assert.ok(f.data.has(`community-message:${channel}:${message}`));
  assert.equal(f.data.get(`community-message:${channel}:${message}`).read[f.ids[1]],undefined);
  const history=await f.command(0,'messages',{channel,after:0});assert.equal(history.messages.length,1);
  assert.equal(history.messages[0].envelope,'a.b.c.d.e');
  assert.equal(f.data.get(`community-channel-owner:${channel}`),f.server.id);
});

test('An old unscoped cleanup job retains ambiguous ciphertext instead of deleting it',async()=>{
  const f=await setup(),channel=id(),message=id();
  f.data.set(`community-gc:${channel}`,channel);
  f.data.set(`community-message:${channel}:${message}`,{id:message,recipients:[],storageBytes:1024});
  await collectCommunityGarbage(f.s.ctx.storage);
  assert.ok(f.data.has(`community-message:${channel}:${message}`));
  assert.equal(f.data.get(`community-channel-owner:${channel}`),'retired');
  assert.equal(f.data.has(`community-gc:${channel}`),false);
  await f.command(0,'channel-create',{channel,name:'Reused',type:'text'},409);
});

test('REAL RSA community lifecycle, independently authenticated joins, owner protection, transfer and durable restart',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  assert.equal(Object.keys(f.server.members).length,3);
  await f.command(1,'delete',{},403);await f.command(0,'leave',{},409);
  await f.command(1,'channel-create',{channel:id(),name:'unauthorized'},403);
  await f.command(0,'transfer',{member:f.ids[1]});await f.command(0,'leave');
  const restart=new LoopDirectory(f.s.ctx);
  assert.equal((await call(restart,identities[0],{op:'get',server:f.server.id})).status,403);
  const get=await call(restart,identities[1],{op:'get',server:f.server.id});const saved=(await get.json()).server;
  assert.equal(saved.owner,f.ids[1]);assert.equal(Object.keys(saved.members).length,2);
  assert.equal((await call(restart,identities[1],{op:'delete',server:saved.id,revision:saved.revision})).status,200);
  assert.deepEqual((await(await call(restart,identities[2],{op:'sync'})).json()).servers,[]);
});

test('Idle sync uses change vectors; deleting a member invalidates other members metadata and removes stale private overrides',async()=>{
  const f=await setup();await f.join(1);
  const channel=Object.keys(f.server.channels)[0];
  await f.command(0,'channel-edit',{channel,overrides:{everyone:{deny:['view']},[f.ids[1]]:{allow:['view']}}});
  const first=await(await call(f.s,identities[0],{op:'sync'})).json();
  assert.equal((await(await call(f.s,identities[0],{op:'sync',version:first.version})).json()).servers,null);
  await f.s.ctx.storage.transaction(tx=>removeCommunityAccount(tx,f.ids[1]));
  const changed=await(await call(f.s,identities[0],{op:'sync',version:first.version})).json();
  assert.ok(changed.version>first.version);assert.ok(Array.isArray(changed.servers));
  assert.equal(changed.servers[0].members[f.ids[1]],undefined);
  assert.equal(changed.servers[0].channels[channel].overrides[f.ids[1]],undefined);
});

test('Receipt updates coalesce without losing readers and disappear when author loses access',async()=>{
  const f=await setup();await f.join(1);await f.join(2);const channel=Object.keys(f.server.channels)[0],message=id();
  await f.command(1,'send',{channel,id:message,envelopes:Object.fromEntries(f.ids.map(x=>[x,'a.b.c.d.e']))});
  await f.command(0,'ack',{channel,ids:[message]});await f.command(2,'ack',{channel,ids:[message]});await f.command(0,'ack',{channel,ids:[message],read:true});
  const updates=await(await call(f.s,identities[1],{op:'receipt-updates',after:0})).json();
  assert.equal(updates.receipts.length,1);const row=updates.receipts[0];
  assert.ok(row.delivered[f.ids[0]]);assert.ok(row.delivered[f.ids[2]]);assert.ok(row.read[f.ids[0]]);assert.equal(row.read[f.ids[2]],undefined);
  await f.command(0,'ack',{channel,ids:[message],read:true});
  assert.equal((await(await call(f.s,identities[1],{op:'receipt-updates',after:updates.cursor})).json()).receipts.length,0);
  await f.command(0,'channel-edit',{channel,overrides:{everyone:{deny:['view']}}});
  const revoked=await(await call(f.s,identities[1],{op:'receipt-updates',after:0})).json();
  assert.deepEqual(revoked.receipts,[]);assert.equal(revoked.cursor,updates.cursor);
  const sync=await(await call(f.s,identities[1],{op:'sync'})).json();assert.equal(sync.heads[channel],undefined);
});

test('Private channel listings, rosters, history, notifications and stale access obey backend overrides',async()=>{
  const f=await setup();await f.join(1);await f.join(2);const channel=id();
  await f.command(0,'channel-create',{channel,name:'private-mods',overrides:{everyone:{deny:['view']},[f.ids[1]]:{allow:['view']}}});
  const privateMember=await(await call(f.s,identities[1],{op:'get',server:f.server.id})).json();
  const stranger=await(await call(f.s,identities[2],{op:'get',server:f.server.id})).json();
  assert.ok(privateMember.server.channels[channel]);assert.equal(stranger.server.channels[channel],undefined);
  for(const op of ['channel','messages','receipts','ack'])assert.equal((await call(f.s,identities[2],{op,server:f.server.id,channel,...(['receipts','ack'].includes(op)?{ids:[]}: {})})).status,403);
  const message=id(),packets={[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'};
  f.events.length=0;
  await f.command(0,'send',{channel,id:message,envelopes:packets});
  assert.ok(f.events.some(e=>e.tag===`alert:${f.ids[1]}`));assert.ok(!f.events.some(e=>e.tag===`alert:${f.ids[2]}`));
  await f.command(0,'channel-edit',{channel,overrides:{everyone:{deny:['view']}}});
  for(const op of ['channel','messages','ack'])assert.equal((await call(f.s,identities[1],{op,server:f.server.id,channel,...(op==='ack'?{ids:[message]}: {})})).status,403);
});

test('Stored encrypted history survives restart and absent recipients; late joiners get no old envelopes; receipts are honest',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0],message=id();
  const data={channel,id:message,envelopes:{[f.ids[0]]:'a.b.c.d.e',[f.ids[1]]:'f.g.h.i.j'}};
  const first=await f.command(0,'send',data);const retry=await f.command(0,'send',data);assert.equal(first.sequence,retry.sequence);
  let receipts=await f.command(0,'receipts',{channel,ids:[message]});assert.deepEqual(receipts.receipts[message].delivered,{});assert.deepEqual(receipts.receipts[message].read,{});
  await f.join(2);const restarted=new LoopDirectory(f.s.ctx);
  const missing=await(await call(restarted,identities[2],{op:'messages',server:f.server.id,channel,after:0})).json();assert.deepEqual(missing.messages,[]);
  const got=await(await call(restarted,identities[1],{op:'messages',server:f.server.id,channel,after:0})).json();assert.equal(got.messages.length,1);assert.equal(got.messages[0].envelope,'f.g.h.i.j');assert.equal(got.messages[0].envelopes,undefined);
  await f.command(1,'ack',{channel,ids:[message]});receipts=await f.command(0,'receipts',{channel,ids:[message]});assert.ok(receipts.receipts[message].delivered[f.ids[1]]);assert.deepEqual(receipts.receipts[message].read,{});
  await f.command(1,'ack',{channel,ids:[message],read:true});assert.ok((await f.command(0,'receipts',{channel,ids:[message]})).receipts[message].read[f.ids[1]]);
  assert.deepEqual((await(await call(restarted,identities[1],{op:'messages',server:f.server.id,channel,after:got.cursor})).json()).messages,[]);
  await f.command(0,'ban',{member:f.ids[1]});assert.equal((await call(restarted,identities[1],{op:'messages',server:f.server.id,channel,after:0})).status,403);
  assert.equal((await call(restarted,identities[1],{op:'join',server:f.server.id})).status,404);
});

test('Deterministic deny precedence, owner override, permission dependencies and live timeout',()=>{
  const owner='a'.repeat(64),member='b'.repeat(64),role=id();
  const s={owner,members:{[owner]:{roles:[]},[member]:{roles:[role]}},banned:[],roles:{everyone:{allow:['view','history','send','react']},[role]:{allow:['send'],deny:['react']}}};
  const c={overrides:{everyone:{deny:['view']},[role]:{allow:['view'],deny:['send']},[member]:{allow:['send'],deny:['react']}}};
  const p=effectiveCommunityPermissions(s,member,c);assert.ok(p.has('view'));assert.ok(p.has('send'));assert.ok(!p.has('react'));
  c.overrides[member].deny.push('view');assert.ok(!effectiveCommunityPermissions(s,member,c).has('send'));assert.ok(effectiveCommunityPermissions(s,owner,c).has('send'));
  c.overrides={};s.members[member].timeoutUntil=Date.now()+10000;assert.ok(effectiveCommunityPermissions(s,member,c).has('history'));assert.ok(!effectiveCommunityPermissions(s,member,c).has('send'));
});

test('Role hierarchy prevents privilege escalation and owner kicks; role deletion cleans overrides and assignment',async()=>{
  const f=await setup();await f.join(1);await f.join(2);const high=id(),low=id(),channel=Object.keys(f.server.channels)[0];
  await f.command(0,'role-set',{role:high,name:'Moderator',position:10,allow:['view','history','manageRole','kick']});
  await f.command(0,'role-set',{role:low,name:'Restricted administrator',position:5,allow:['manageServer']});
  await f.command(0,'member-roles',{member:f.ids[1],roles:[high]});
  await f.command(1,'member-roles',{member:f.ids[2],roles:[low]},403);
  await f.command(1,'role-set',{role:id(),name:'Escalation',position:2,allow:['ban']},403);
  await f.command(1,'kick',{member:f.ids[0]},403);
  await f.command(0,'channel-edit',{channel,overrides:{[low]:{deny:['send']}}});
  await f.command(0,'role-delete',{role:low});assert.equal(f.server.channels[channel].overrides[low],undefined);
  await f.command(0,'role-delete',{role:high});assert.deepEqual(f.server.members[f.ids[1]].roles,[]);
});

test('Invites are bounded, revocable, authenticated and require explicit current rules acceptance',async()=>{
  const f=await setup();await f.command(0,'edit',{public:false,rules:'Be kind.'});
  const invite=await f.command(0,'invite',{maxUses:1});const preview=await(await call(f.s,identities[1],{op:'invite-preview',invite:invite.invite})).json();assert.equal(preview.preview.rules,'Be kind.');assert.equal(preview.server,undefined);
  assert.equal((await call(f.s,identities[1],{op:'join',invite:invite.invite})).status,409);
  assert.equal((await call(f.s,identities[1],{op:'join',invite:invite.invite,rulesVersion:preview.preview.rulesVersion})).status,200);
  assert.equal((await call(f.s,identities[2],{op:'join',invite:invite.invite,rulesVersion:preview.preview.rulesVersion})).status,404);
  const fresh=await(await call(f.s,identities[0],{op:'get',server:f.server.id})).json();
  const second=await(await call(f.s,identities[0],{op:'invite',server:f.server.id,revision:fresh.server.revision})).json();
  await call(f.s,identities[0],{op:'invite-revoke',server:f.server.id,revision:second.server.revision,invite:second.invite});
  assert.equal((await call(f.s,identities[2],{op:'join',invite:second.invite})).status,404);
});

test('Channel delete, stale revisions and injected disk failure cannot expose or partially publish state',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0];
  await f.command(0,'edit',{name:'New name',revision:0},409);
  const original=f.s.ctx.storage.put;
  f.s.ctx.storage.put=async function(k,v){if(k===`community:${f.server.id}`)throw new Error('Synthetic disk error');return original.call(this,k,v);};
  await f.command(0,'kick',{member:f.ids[1]},503);f.s.ctx.storage.put=original;
  assert.equal((await(await call(f.s,identities[1],{op:'sync'})).json()).servers.length,1);
  await f.command(0,'channel-delete',{channel});assert.equal((await call(f.s,identities[1],{op:'messages',server:f.server.id,channel})).status,404);
});


test('Safety reports disclose only consented text and are filtered by current channel permissions',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const channel=Object.keys(f.server.channels)[0],message=id();
  await f.command(1,'send',{channel,id:message,envelopes:Object.fromEntries(f.ids.map(v=>[v,'a.b.c.d.e']))});
  await f.command(1,'report-create',{channel,message,reason:'Please review'});
  const reports=await f.command(0,'report-list');assert.equal(reports.reports.length,1);assert.equal(reports.reports[0].evidence,null);
  assert.equal((await f.command(2,'report-list')).reports.length,0);
  await f.command(1,'report-create',{channel,message,reason:'Duplicate'},409);
  await f.command(2,'report-resolve',{report:reports.reports[0].id},403);
  await f.command(0,'report-resolve',{report:reports.reports[0].id});
  assert.equal((await f.command(0,'report-list')).reports.length,0);
  await f.command(1,'safety-set',{rules:{burst:3,window:60,mentions:2,links:1,duplicates:true}},403);
  await f.command(0,'safety-set',{rules:{burst:3,window:60,mentions:2,links:1,duplicates:true}});
  for(let i=0;i<3;i++)await f.command(2,'send',{channel,id:id(),envelopes:Object.fromEntries(f.ids.map(v=>[v,'a.b.c.d.e']))});
  await f.command(2,'send',{channel,id:id(),envelopes:Object.fromEntries(f.ids.map(v=>[v,'a.b.c.d.e']))},429);
});

test('Bot grants restrict encrypted history and writes; token revocation closes webhooks and event subscriptions',async()=>{
  const f=await setup();await f.join(1);await f.join(2);
  const [channel,hidden]=Object.keys(f.server.channels);
  const installed=await f.command(0,'integration-install',{member:f.ids[1],name:'Test bot',channels:[channel],scopes:['view','history','send','react'],events:['message','command'],commands:['ping'],expiresIn:3600});
  const token=installed.token;assert.equal(token.length,43);
  const projected=(await f.command(2,'get')).server;
  assert.equal(projected.integrations,undefined);assert.equal(projected.members[f.ids[1]].bot,true);
  assert.equal(JSON.stringify(projected).includes(token),false);
  await f.command(1,'channel',{channel:hidden},403);
  await f.command(1,'invite',{maxUses:1,expiresIn:3600},403);
  await f.command(0,'get');
  const command={member:f.ids[1],name:'ping'},message=id(),envelopes=Object.fromEntries(f.ids.map(v=>[v,'a.b.c.d.e']));
  const payload={channel,id:message,envelopes,command};
  await f.command(2,'send',payload);await f.command(2,'send',payload);
  const events=await f.command(1,'integration-events',{token,after:0});
  assert.equal(events.events.length,1);assert.equal(events.events[0].command,'ping');
  await f.command(1,'integration-events',{token:'a'.repeat(43),after:0},403);
  await f.command(2,'integration-events',{token,after:0},403);
  await f.command(1,'integration-webhook',{token,event:{op:'send',server:f.server.id,channel,id:id(),revision:f.server.revision,envelopes}});
  await f.command(0,'integration-revoke',{member:f.ids[1]});
  await f.command(1,'integration-events',{token,after:0},403);
  await f.command(1,'messages',{channel,after:0},403);
  await f.command(1,'get',{},403);
  assert.equal(f.server.members[f.ids[1]],undefined);
  assert.equal((f.data.get(`community-user:${f.ids[1]}`)??[]).includes(f.server.id),false);
  await f.command(0,'transfer',{member:f.ids[1]},403);
});


test('Bot subscriptions omit messages not addressed to the bot and metadata from deleted channels',async()=>{
  const f=await setup();await f.join(1);await f.join(2);const channel=Object.keys(f.server.channels)[0];
  const {token}=await f.command(0,'integration-install',{member:f.ids[1],name:'Private bot',channels:[channel],scopes:['view','history'],events:['message'],commands:[],expiresIn:3600});
  await f.command(0,'send',{channel,id:id(),envelopes:Object.fromEntries(f.ids.map(v=>[v,'a.b.c.d.e']))});
  assert.equal((await f.command(1,'integration-events',{token,after:0})).events.length,1);
  await f.command(0,'channel-edit',{channel,overrides:{[f.ids[1]]:{deny:['view']}}});
  await f.command(0,'send',{channel,id:id(),envelopes:Object.fromEntries([f.ids[0],f.ids[2]].map(v=>[v,'a.b.c.d.e']))});
  await f.command(0,'channel-edit',{channel,overrides:{}});
  assert.equal((await f.command(1,'integration-events',{token,after:0})).events.length,1);
  await f.command(0,'channel-delete',{channel});
  assert.equal((await f.command(1,'integration-events',{token,after:0})).events.length,0);
});
test('Shared members: introductions are scoped, profiles stay ciphertext, offline DMs need no friendship and blocks revoke access',async()=>{
  const f=await setup();await f.join(1);
  const route=(index,action,data)=>call(f.s,identities[index],data,action);
  const a=f.ids[0],b=f.ids[1],stranger=f.ids[2];
  assert.equal((await route(2,'member-open',{server:f.server.id,peer:a,message:true})).status,403);
  assert.equal((await route(0,'member-open',{server:f.server.id,peer:stranger,message:true})).status,403);
  assert.equal((await route(0,'member-open',{server:f.server.id,peer:b,message:false})).status,200);
  let contacts=(await(await route(1,'member-sync',{})).json()).contacts;
  assert.equal(contacts[0].identity,a);assert.equal(contacts[0].certificate,identities[0].certificate);assert.equal(contacts[0].dm,false);
  assert.equal((await(await route(0,'sync',{})).json()).requests.length,0);
  const packet={peer:b,id:id(),envelope:'a.b.c.d.e',alert:true,retain:true};
  assert.equal((await route(0,'mail-send',packet)).status,403); // Looking at a profile grants no DM route.
  const profile='a.b.c.d.e',profileId=id();
  assert.equal((await route(0,'profile-open',{peer:b,id:profileId,version:1,bytes:profile.length,hash:createHash('sha256').update(profile).digest('hex')})).status,200);
  assert.equal((await route(0,'profile-put',{peer:b,id:profileId,index:0,data:profile})).status,200);
  assert.equal((await route(0,'profile-commit',{peer:b,id:profileId})).status,200);
  assert.equal((await(await route(1,'profile-get',{peer:a,id:profileId,index:0})).json()).data,profile);
  assert.equal((await route(2,'profile-get',{peer:a})).status,403);
  await route(1,'register',{username:'community_test_1',capabilities:['communities-v1']});
  assert.equal((await route(0,'member-open',{server:f.server.id,peer:b,message:true})).status,426);
  await route(1,'register',{username:'community_test_1',capabilities:['communities-v1','member-dms-v1','moderation-v1']});
  assert.equal((await route(0,'member-open',{server:f.server.id,peer:b,message:true})).status,200);
  assert.equal((await route(0,'mail-send',packet)).status,200);
  assert.equal((await(await route(1,'mail-fetch',{})).json()).messages[0].id,packet.id);
  // Conversations already introduced continue after leaving the server.
  await f.command(1,'leave');
  assert.equal((await route(0,'mail-send',{...packet,id:id()})).status,200);
  assert.equal((await route(1,'contact',{peer:a,action:'block'})).status,200);
  assert.equal((await route(0,'mail-send',{...packet,id:id()})).status,404);
  assert.equal((await route(0,'profile-get',{peer:b})).status,404);
  assert.deepEqual((await(await route(0,'member-sync',{})).json()).contacts,[]);
  await route(1,'unregister',{});
  assert.equal(await f.s.ctx.storage.get(`member-contact-index:${b}`),undefined);
  assert.deepEqual(await f.s.ctx.storage.get(`member-contact-index:${a}`),[]);
});

test('Member contact quota rolls back both indexes and rejects self/bot/forged scope',async()=>{
  const f=await setup();await f.join(1);
  const route=(i,data)=>call(f.s,identities[i],data,'member-open');
  assert.equal((await route(0,{server:f.server.id,peer:f.ids[0],message:true})).status,400);
  assert.equal((await route(0,{server:f.server.id,group:id(),peer:f.ids[1],message:true})).status,400);
  await f.s.ctx.storage.put(`member-contact-index:${f.ids[1]}`,Array.from({length:128},(_,i)=>i.toString(16).padStart(64,'0')));
  assert.equal((await route(0,{server:f.server.id,peer:f.ids[1],message:true})).status,429);
  assert.equal(await f.s.ctx.storage.get(`member-contact-index:${f.ids[0]}`),undefined);
});


test('Discovery searches approved metadata, paginates, hides and removes private/unlisted listings immediately',async()=>{
  const f=await setup();
  await f.command(0,'edit',{discoverable:true,category:'study',tags:['maths']});
  const search=async(extra={})=>{const r=await call(f.s,identities[1],{op:'discover',query:'maths',...extra});assert.equal(r.status,200);return r.json();};
  let found=await search({category:'study',sort:'new',offset:0});
  assert.equal(found.servers.length,1);assert.equal(found.servers[0].id,f.server.id);
  for(const field of ['channels','roles','owner','invites','branding','banned','membersList'])assert.equal(found.servers[0][field],undefined);
  assert.equal((await search({category:'gaming'})).servers.length,0);
  assert.equal((await search({offset:20})).servers.length,0);
  await f.command(0,'edit',{discoverable:false});assert.equal((await search()).servers.length,0);
  await f.join(1); // Public unlisted is still joinable by explicit server link.
  await f.command(0,'edit',{public:false,discoverable:true});assert.equal((await search()).servers.length,0);
  await f.command(0,'edit',{public:true,discoverable:true});
  let r=await call(f.s,identities[2],{op:'discovery-hide',server:f.server.id,hidden:true});assert.equal(r.status,200);
  r=await call(f.s,identities[2],{op:'discover',query:''});assert.equal((await r.json()).servers.length,0);
  r=await call(f.s,identities[2],{op:'discovery-report',server:f.server.id,reason:'Misleading category'});assert.equal(r.status,200);
  r=await call(f.s,identities[2],{op:'discovery-report',server:f.server.id,reason:'Again'});assert.equal(r.status,429);
  r=await call(f.s,identities[2],{op:'discovery-reports',server:f.server.id});assert.equal(r.status,403);
  r=await call(f.s,identities[0],{op:'discovery-reports',server:f.server.id});assert.equal((await r.json()).reports.length,1);
});

test('Role descriptions, icons, colors and mention settings survive sync without granting hierarchy powers',async()=>{
  const f=await setup();await f.join(1);const role=id();
  await f.command(0,'role-set',{role,name:'Example role',description:'A configurable role',icon:'⭐',mentionable:true,hoist:true,color:0xff123456,position:5,allow:['view','history'],deny:[]});
  assert.equal(f.server.roles[role].description,'A configurable role');assert.equal(f.server.roles[role].mentionable,true);
  await f.command(1,'role-set',{role,name:'Escalation',position:100,allow:['manageServer'],deny:[]},403);
  const fetched=await f.command(1,'get');assert.equal(fetched.server.roles[role].color,0xff123456);
});
test('Authenticated server mentions are durable, idempotent and bound to the message acceptance hash',async()=>{
  const f=await setup();await f.join(1);const channel=Object.keys(f.server.channels)[0];
  const mentions={users:[f.ids[1]],roles:[],everyone:false,here:false};
  const message={id:id(),channel,envelopes:Object.fromEntries(f.ids.slice(0,2).map(x=>[x,'a.b.c.d.e'])),mentions};
  const accepted=await f.command(0,'send',message);await f.command(0,'send',message);
  const history=await f.command(1,'messages',{channel,after:0});assert.equal(history.messages.length,1);
  assert.deepEqual(history.messages[0].mentionRecipients,[f.ids[1]]);
  await f.command(0,'send',{...message,mentions:{...mentions,users:[]}},409);
  const proof=await call(f.s,identities[0],{op:'send-status',server:f.server.id,channel,id:message.id,hash:communityMessageHash(message)});
  assert.equal((await proof.json()).sequence,accepted.sequence);
  await f.command(1,'send',{...message,id:id(),mentions:{...mentions,users:[],everyone:true}},403);
});


test('Legacy clients receive duplicate filtering disabled, including servers with an old saved rule',async()=>{
  const f=await setup();await f.join(1);
  f.data.get(`community:${f.server.id}`).safety={burst:12,window:5,mentions:10,links:8,duplicates:true};
  assert.equal((await f.command(1,'get')).server.safety.duplicates,false);
  assert.equal((await f.command(0,'safety-get')).rules.duplicates,false);
  await f.command(0,'safety-set',{rules:{burst:12,window:5,mentions:10,links:8,duplicates:true}});
  assert.equal(f.data.get(`community:${f.server.id}`).safety.duplicates,false);
  await f.command(0,'get');
  const channel=Object.keys(f.server.channels)[0];
  const message={channel,id:id(),envelopes:Object.fromEntries(f.ids.slice(0,2).map(v=>[v,'a.b.c.d.e']))};
  await f.command(1,'send',message);await f.command(1,'send',message);
  await f.command(1,'send',{...message,id:id()});
  const history=await f.command(1,'messages',{channel,after:0});
  assert.equal(history.messages.length,2,'Same ID is a retry; another ID is an intentional repeated send');
});


async function words(f,who,op,data={},status=200){
  const response=await call(f.s,identities[who],{op,server:f.server.id,...(['word-set','word-delete'].includes(op)?{revision:f.server.revision}:{}),...data});
  assert.equal(response.status,status,`${op}: ${await response.clone().text()}`);
  const body=await response.json();
  if(body.changedMetadata)await f.command(0,'get');
  return body;
}
test('Moderation: only owner edits paged literal rules; duplicates, stale revisions and invalid durations fail',async()=>{
  const f=await setup();await f.join(1);const rule=id();
  await words(f,1,'word-set',{rule,word:'bad phrase',action:'timeout',minutes:5},403);
  await words(f,0,'word-set',{rule,word:'  BAD   Phrase ',action:'timeout',minutes:5});
  const page=await words(f,1,'word-list');assert.equal(page.rules[0].word,'bad phrase');assert.equal(page.rules[0].minutes,5);
  await words(f,0,'word-set',{rule:id(),word:'bad phrase',action:'ban'},409);
  await words(f,0,'word-set',{rule:id(),word:'other',action:'timeout',minutes:0},400);
  await words(f,0,'word-set',{rule:id(),word:'other',action:'ban',minutes:5},400);
  assert.throws(()=>normalizedWord(' \n '));assert.throws(()=>normalizedWord('a\u0000b'));
  await words(f,0,'word-set',{rule,word:'different',action:'kick',revision:f.server.revision-1},409);
  await words(f,0,'word-delete',{rule});assert.equal((await words(f,1,'word-list')).rules.length,0);
});
test('Moderation: timeout and nickname have independent role permissions and hierarchy protection',async()=>{
  const f=await setup();await f.join(1);await f.join(2);const role=id();
  await f.command(0,'role-set',{role,name:'Timeout moderator',position:5,allow:['timeout','manageNickname']});
  await f.command(0,'member-roles',{member:f.ids[1],roles:[role]});
  await f.command(1,'kick',{member:f.ids[2]},403);await f.command(1,'ban',{member:f.ids[2]},403);
  const until=Date.now()+5*60000;await f.command(1,'timeout',{member:f.ids[2],until});
  const stored=await f.s.ctx.storage.get(`community:${f.server.id}`),channel=Object.values(stored.channels).find(c=>c.type==='text');
  assert.equal(effectiveCommunityPermissions(stored,f.ids[2],channel).has('send'),false);
  assert.equal(effectiveCommunityPermissions(stored,f.ids[2],channel).has('speak'),false);
  assert.equal(effectiveCommunityPermissions(stored,f.ids[2],channel,until+1).has('send'),true);
  await f.command(1,'nickname',{member:f.ids[2],nickname:'Server only'});assert.equal(f.server.members[f.ids[2]].nickname,'Server only');
  await f.command(2,'nickname',{nickname:'No permission'},403);
  await f.command(1,'nickname',{member:f.ids[0],nickname:'Owner'},403);
  await f.command(1,'timeout',{member:f.ids[0],until},403);
  await f.command(1,'timeout',{member:f.ids[2],until:0});assert.equal(f.server.members[f.ids[2]].timeoutUntil,0);
});
test('Moderation: timed consequences are server enforced, retries do not extend them and targets cannot be forged',async()=>{
  const f=await setup();await f.join(1);const rule=id(),event=id(),channel=Object.values(f.server.channels).find(c=>c.type==='text').id;
  await words(f,0,'word-set',{rule,word:'forbidden',action:'timeout',minutes:3});
  const data={rule,event,version:f.server.wordRuleVersion,channel};
  const first=await words(f,1,'word-violation',data);assert.equal(first.action,'timeout');
  const again=await words(f,1,'word-violation',data);assert.equal(again.until,first.until);
  await words(f,1,'word-violation',{...data,event:id(),member:f.ids[0]},400);
  await words(f,1,'word-violation',{...data,rule:id()},409);
  const send=await call(f.s,identities[1],{op:'send',server:f.server.id,channel,revision:f.server.revision,id:id(),envelopes:{}});assert.equal(send.status,403);
});
test('Moderation: kick permits a later join, ban prevents it, unban restores access and the owner is never removed',async()=>{
  const f=await setup();await f.join(1);const rule=id(),channel=Object.values(f.server.channels).find(c=>c.type==='text').id;
  await words(f,0,'word-set',{rule,word:'blocked',action:'kick'});
  const event=id(),payload={rule,event,channel,version:f.server.wordRuleVersion};
  assert.equal((await words(f,1,'word-violation',payload)).removed,f.server.id);
  assert.equal((await words(f,1,'word-violation',payload)).action,'kick');await f.join(1);
  await words(f,1,'word-violation',payload,409);
  await words(f,0,'word-set',{rule,word:'blocked',action:'ban'});
  await words(f,1,'word-violation',{rule,event:id(),channel,version:f.server.wordRuleVersion});
  assert.equal((await call(f.s,identities[1],{op:'join',server:f.server.id})).status,404);
  await f.command(0,'unban',{member:f.ids[1]});await f.join(1);
  const result=await words(f,0,'word-violation',{rule,event:id(),channel,version:f.server.wordRuleVersion});
  assert.equal(result.action,'block');assert.ok(f.server.members[f.ids[0]]);
});
test('Moderation: stale/missing policy versions reject new sends; a previously accepted retry is never punished',async()=>{
  const f=await setup(),channel=Object.values(f.server.channels).find(c=>c.type==='text').id,rule=id(),message=id(),envelopes={[f.ids[0]]:'a.b.c.d.e'};
  await f.command(0,'send',{channel,id:message,envelopes});
  await words(f,0,'word-set',{rule,word:'blocked',action:'ban'});
  await f.command(0,'send',{channel,id:id(),envelopes},426);
  await f.command(0,'send',{channel,id:id(),envelopes,wordVersion:0},409);
  await f.command(0,'send',{channel,id:id(),envelopes,wordVersion:f.server.wordRuleVersion,text:'plaintext'},400);
  await f.command(0,'send',{channel,id:message,envelopes});
});
test('Moderation: rules page beyond 100 without growing server metadata and deletion garbage collection releases storage',async()=>{
  const f=await setup();
  for(let n=0;n<105;n++)await words(f,0,'word-set',{rule:String(n).padStart(24,'0'),word:`word${n}`,action:'block'});
  const first=await words(f,0,'word-list');assert.equal(first.rules.length,100);assert.equal(first.more,true);
  const second=await words(f,0,'word-list',{after:first.after});assert.equal(second.rules.length,5);
  assert.equal(f.server.wordRuleCount,105);assert.equal(f.server.wordRules,undefined);
  await f.command(0,'delete');for(let n=0;n<10&&await collectCommunityGarbage(f.s.ctx.storage);n++);
  assert.equal((await f.s.ctx.storage.list({prefix:`community-word:${f.server.id}:`})).size,0);
  assert.equal(await f.s.ctx.storage.get('community-storage-bytes'),0);
});
test('Moderation: older clients can still parse ordinary servers without losing newer role grants',async()=>{
  const f=await setup(),role=id();await f.command(0,'role-set',{role,name:'New grants',position:2,allow:['timeout','manageNickname']});
  const user=await f.s.ctx.storage.get('user:community_test_0');user.capabilities=user.capabilities.filter(p=>p!=='moderation-v1');await f.s.ctx.storage.put('user:community_test_0',user);
  const view=await f.command(0,'get');assert.ok(view.server.permissions.length<=25);assert.deepEqual(view.server.roles[role].allow,[]);
  await f.command(0,'role-set',{role,name:'Old client edit',position:2,allow:[]},426);
});

test('Moderation: a failed punishment commit rolls back membership, ban and audit atomically',async()=>{
  const f=await setup();await f.join(1);const rule=id(),channel=Object.values(f.server.channels).find(c=>c.type==='text').id;
  await words(f,0,'word-set',{rule,word:'blocked',action:'ban'});
  const before=await f.s.ctx.storage.get(`community:${f.server.id}`),put=f.s.ctx.storage.put;
  f.s.ctx.storage.put=async function(k,v){if(typeof k==='string'&&k.startsWith('community-word-attempt:'))throw new Error('Injected commit failure');return put.call(this,k,v);};
  await words(f,1,'word-violation',{rule,event:id(),channel,version:f.server.wordRuleVersion},503);
  f.s.ctx.storage.put=put;
  assert.deepEqual(await f.s.ctx.storage.get(`community:${f.server.id}`),before);
  assert.ok((await f.s.ctx.storage.get(`community-user:${f.ids[1]}`)).includes(f.server.id));
});
