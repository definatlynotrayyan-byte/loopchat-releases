import {resolveMentions} from './message_mentions.mjs';
import {serverDiscovery,discoveryMetadata} from './server_discovery.mjs';
import {serverSafetyRequest,projectSafety,restrictIntegration,enforceBurst,integrationEvent,validateCommand} from './server_safety.mjs';
import {randomBytes,createHash} from 'node:crypto';
import {serverBrandImage,serverBrandAnimation} from './server_branding.mjs';
import {serverExpressionRequest,retireServerExpressions} from './server_expressions.mjs';
import {pushOptions} from './push_registration.mjs';
import {wordRequest,requireWordVersion,collectWordGarbage} from './server_words.mjs';

export const communityPermissions = Object.freeze([
  'view','history','send','react','upload','voiceMessage','createThread','manageThread',
  'pin','manageMessage','mentionEveryone','invite','connect','speak','video','screen',
  'soundboard','move','mute','manageChannel','manageRole','manageServer','kick','ban','timeout','manageNickname','audit',
]);
const defaults=['view','history','send','react','upload','voiceMessage','createThread','invite','connect','speak','video','screen','soundboard'];
const contentPermissions=['history','send','react','upload','voiceMessage','createThread','manageThread','pin','manageMessage','connect','speak','video','screen','soundboard'];
const writing=['send','react','upload','voiceMessage','createThread','speak','video','screen','soundboard','mentionEveryone'];
const idPattern=/^[A-Za-z0-9_-]{24}$/;
const identityPattern=/^[a-f0-9]{64}$/;
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const key=()=>randomBytes(18).toString('base64url');
const clone=value=>structuredClone(value);
export const communityStorageBudget=256*1024*1024;

export function communityMessageHash(data){
  const envelopes=Object.entries(data.envelopes).sort(([a],[b])=>a.localeCompare(b));
  const base=data.attachment?{attachment:data.attachment,voice:data.voice===true,envelopes}:data.action?{action:data.action,target:data.target,envelopes}:envelopes;
  const payload=data.command?{command:data.command,payload:base}:base;
  return createHash('sha256').update(JSON.stringify(data.mentions?{mentions:data.mentions,payload}:payload)).digest('hex');
}

async function reserveChannel(storage,server,channel){
  // Channel IDs also index encrypted inboxes and client drafts. They must
  // never be reusable in another server, even after deleting a channel.
  const key=`community-channel-owner:${channel}`;
  if(await storage.get(key))throw fail('Channel identifier already exists. Try again.',409);
  let start;
  for(;;){
    // Old previews predate the index. Check them in bounded pages without
    // moving any messages or loading the entire directory into memory.
    const rows=await storage.list({prefix:'community:',...(start?{start}:{}),limit:4});
    for(const value of rows.values())if(value.channels?.[channel])throw fail('Channel identifier already exists. Try again.',409);
    if(rows.size<4)break;
    start=[...rows.keys()].at(-1)+'\0';
  }
  if((await storage.list({prefix:`community-message:${channel}:`,limit:1})).size||await storage.get(`community-gc:${channel}`))throw fail('Channel identifier already exists. Try again.',409);
  await storage.put(key,server);
}

async function bindExistingChannel(storage,server,channel){
  const key=`community-channel-owner:${channel}`,owner=await storage.get(key);
  if(owner){if(owner!==server)throw fail('Channel unavailable',403);return;}
  let start;
  for(;;){
    const rows=await storage.list({prefix:'community:',...(start?{start}:{}),limit:4});
    if([...rows.values()].some(value=>value.id!==server&&value.channels?.[channel]))throw fail('Channel unavailable',403);
    if(rows.size<4)break;
    start=[...rows.keys()].at(-1)+'\0';
  }
  await storage.put(key,server);
}
async function queueChannelGarbage(storage,server,channel){
  try{await bindExistingChannel(storage,server,channel);}catch(error){
    if(error.status!==403)throw error;
    // Earlier previews could contain duplicate IDs. Retain ambiguous bytes;
    // deleting one server must never delete another server's ciphertext.
    await storage.put(`community-gc-quarantine:${server}:${channel}`,true);return;
  }
  await storage.put(`community-gc:${channel}`,{server,channel});
}
export async function collectCommunityGarbage(storage){
  const wordGarbage=await collectWordGarbage(storage);
  const jobs=await storage.list({prefix:'community-gc:',limit:1});
  for(const [job,reference]of jobs){
    if(typeof reference!=='object'||!reference?.server||!reference.channel||await storage.get(`community-channel-owner:${reference.channel}`)!==reference.server){
      const channel=job.slice('community-gc:'.length);
      await storage.put(`community-gc-quarantine:${channel}`,true);
      if(!await storage.get(`community-channel-owner:${channel}`))await storage.put(`community-channel-owner:${channel}`,'retired');
      await storage.delete(job);continue;
    }
    const channel=reference.channel;
    const rows=await storage.list({prefix:`community-message:${channel}:`,limit:2});
    for(const [key,row]of rows)await storage.transaction(async tx=>{
      for(const id of row.recipients)await tx.delete(`community-inbox:${id}:${channel}:${String(row.sequence).padStart(16,'0')}`);
      if(row.receiptVersion)await tx.delete(`community-receipt-index:${row.from}:${String(row.receiptVersion).padStart(16,'0')}`);
      await tx.delete(key);
      await tx.put('community-storage-bytes',Math.max(0,(await tx.get('community-storage-bytes')??0)-(row.storageBytes??0)));
    });
    if(rows.size<2){await storage.delete(job);await storage.delete(`community-sequence:${channel}`);}
  }
  return wordGarbage||(await storage.list({prefix:'community-gc:',limit:1})).size>0;
}
export function mayModerateCommunity(server,actor,target,permission,channel=null){
  try{requirePermission(server,actor,permission,channel);return !!server.members[target]&&target!==actor&&target!==server.owner&&topRole(server,actor)>topRole(server,target);}catch{return false;}
}
function text(value,max,empty=false,multiline=false){if(typeof value!=='string'||value.length>max||(multiline?/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/:/[\u0000-\u001f\u007f]/).test(value)||(!empty&&!value.trim()))throw fail('Invalid community text');return value.trim();}
function integer(value,min,max){if(!Number.isSafeInteger(value)||value<min||value>max)throw fail('Invalid community number');return value;}
function fields(data,names){if(Object.keys(data).some(name=>!['op',...names].includes(name)))throw fail('Unknown community field');}
function permissions(value){if(!Array.isArray(value)||value.length>communityPermissions.length||new Set(value).size!==value.length||value.some(p=>!communityPermissions.includes(p)))throw fail('Invalid permissions');return [...value];}
function override(value){if(!value||Object.keys(value).some(k=>!['allow','deny'].includes(k)))throw fail('Invalid permission override');return {allow:permissions(value.allow??[]),deny:permissions(value.deny??[])};}
function layer(result,values){const allow=new Set(),deny=new Set();for(const value of values){for(const p of value?.allow??[])allow.add(p);for(const p of value?.deny??[])deny.add(p);}for(const p of allow)result.add(p);for(const p of deny)result.delete(p);}

// @everyone -> aggregate server roles -> channel @everyone -> aggregate channel
// roles -> member override. Deny wins within a layer; the next layer may override.
// Only the current owner bypasses overrides. No membership means no permissions.
export function effectiveCommunityPermissions(server,actor,channel=null,now=Date.now()){
  const member=server.members[actor];
  if(server.deleted||!member||server.banned.includes(actor))return new Set();
  if(server.owner===actor)return new Set(communityPermissions);
  const result=new Set();layer(result,[server.roles.everyone]);
  layer(result,member.roles.map(id=>server.roles[id]));
  if(channel){
    layer(result,[channel.overrides.everyone]);
    layer(result,member.roles.map(id=>channel.overrides[id]));
    layer(result,[channel.overrides[actor]]);
    if(!result.has('view'))for(const p of contentPermissions)result.delete(p);
  }
  if(member.timeoutUntil>now||server.rules&&member.rulesVersion!==server.rulesVersion)for(const p of writing)result.delete(p);
  if(channel?.parent){
    const parent=server.channels[channel.parent];
    if(!parent||parent.parent||parent.deleted)return new Set();
    const inherited=effectiveCommunityPermissions(server,actor,parent,now);
    for(const permission of [...result])if(!inherited.has(permission))result.delete(permission);
    if(channel.threadPrivate&&!channel.members?.includes(actor)&&!inherited.has('manageThread'))result.delete('view');
    if(!result.has('view'))for(const p of contentPermissions)result.delete(p);
    if(channel.closed&&!inherited.has('manageThread'))for(const p of ['send','upload','voiceMessage','createThread'])result.delete(p);
  }
  return restrictIntegration(server,actor,channel,result,now);
}
function removeChannelMember(server,member){for(const c of Object.values(server.channels)){delete c.overrides[member];if(c.parent)c.members=c.members.filter(id=>id!==member);}for(const e of Object.values(server.events??{})){e.interested=e.interested.filter(id=>id!==member);if(e.host===member)e.host=server.owner;}}
function requirePermission(server,actor,permission,channel=null){if(!effectiveCommunityPermissions(server,actor,channel).has(permission))throw fail('You do not have permission for this action',403);}
function topRole(server,actor){return server.owner===actor?Infinity:Math.max(0,...server.members[actor].roles.filter(id=>!server.roles[id]?.selfAssignable&&!server.onboarding?.roles?.includes(id)).map(id=>server.roles[id]?.position??0));}
function safeOptionalRole(server,id){
  const role=server.roles[id];
  return id!=='everyone'&&!!role&&role.allow.every(p=>defaults.includes(p))&&
    Object.values(server.channels).every(c=>(c.overrides[id]?.allow??[]).every(p=>defaults.includes(p)));
}
function moderate(server,actor,target,permission){
  requirePermission(server,actor,permission);
  if(!server.members[target]||target===actor||target===server.owner||topRole(server,actor)<=topRole(server,target))throw fail('This member is protected by the role hierarchy',403);
}
async function person(storage,id){const name=await storage.get(`identity:${id}`);return name?await storage.get(`user:${name}`):null;}
async function bump(storage,id){const k=`community-version:${id}`;await storage.put(k,(await storage.get(k)??0)+1);}
async function indexMember(storage,id,server,add){const k=`community-user:${id}`,ids=await storage.get(k)??[];if(add&&!ids.includes(server)){if(ids.length>=100)throw fail('Community membership storage capacity reached',507);ids.push(server);}await storage.put(k,add?ids:ids.filter(x=>x!==server));await bump(storage,id);}
async function activeServerCount(storage){
  const saved=await storage.get('community-active-count');
  if(Number.isSafeInteger(saved)&&saved>=0)return saved;
  // Older releases counted deleted servers forever. Initialize a separate
  // active counter without rewriting historical records or reusing IDs.
  let count=0,start;
  for(;;){const rows=await storage.list({prefix:'community:',...(start?{start}:{}),limit:4});
    for(const server of rows.values())if(!server.deleted)count++;
    if(rows.size<4)break;start=[...rows.keys()].at(-1)+'\0';
  }
  await storage.put('community-active-count',count);return count;
}
function project(server,actor,extended=true){
  const result=clone(server);delete result.audit;delete result.invites;
  result.channels=Object.fromEntries(Object.entries(result.channels).filter(([,c])=>effectiveCommunityPermissions(server,actor,c).has('view')).map(([id,c])=>[id,{...c,permissions:[...effectiveCommunityPermissions(server,actor,c)]}]));
  result.events=Object.fromEntries(Object.entries(result.events??{}).filter(([,e])=>result.channels[e.channel]).map(([id,e])=>{delete e.reminded;return [id,e];}));
  result.onboarding={recommended:(server.onboarding?.recommended??Object.keys(server.channels).slice(0,3)).filter(id=>result.channels[id]),roles:server.onboarding?.roles??[]};
  result.permissions=[...effectiveCommunityPermissions(server,actor)];
  // Non-moderators do not receive other members' timeout or screening records.
  result.members=Object.fromEntries(Object.entries(result.members).map(([id,m])=>[id,{roles:m.roles,nickname:m.nickname??'',name:m.name??'Member',username:m.username??'',...(id===actor||result.permissions.includes('timeout')?{timeoutUntil:m.timeoutUntil??0}:{}),...(id===actor?{rulesVersion:m.rulesVersion}: {})}]));
  projectSafety(result,server,actor,effectiveCommunityPermissions);
  if(!result.permissions.includes('ban'))delete result.banned;
  if(!extended){
    const legacy=p=>p.filter(v=>!['timeout','manageNickname'].includes(v));
    result.permissions=legacy(result.permissions);
    for(const c of Object.values(result.channels))c.permissions=legacy(c.permissions);
    for(const r of Object.values(result.roles)){r.allow=legacy(r.allow);r.deny=legacy(r.deny);}
  }
  return result;
}
function audit(server,actor,action,target){server.audit??=[];server.audit.push({id:key(),actor,action,target:target??null,at:Date.now()});if(server.audit.length>200)server.audit.shift();}
function wake(directory,ids,alert=null,alertIds=null){
  for(const id of ids){
    for(const socket of directory.ctx.getWebSockets?.(`event:${id}`)??[])try{socket.send(JSON.stringify({account:id}));}catch{socket.close();}
    if(!alert||alertIds&&!alertIds.includes(id))continue;
    for(const socket of directory.ctx.getWebSockets?.(`alert:${id}`)??[])try{socket.send(JSON.stringify({account:id,chat:alert.channel,id:alert.id,actor:alert.actor,...(alert.kind?{kind:alert.kind,until:alert.until}:{})}));}catch{socket.close();}
    directory.ctx.waitUntil?.((async()=>{
      const registration=await directory.ctx.storage.get(`push:${id}`);
      if(!registration||registration.until<=Date.now()||!directory.push.secret)return;
      const k=`push-rate:${alert.actor}:${id}`,last=await directory.ctx.storage.get(k)??0;
      if(Date.now()-last<20000)return;
      await directory.ctx.storage.put(k,Date.now());
      if(alert.kind==='event'){
        const s=await directory.ctx.storage.get(`community:${alert.server}`),e=s?.events?.[alert.id],c=s?.channels[e?.channel];
        if(!e||e.cancelled||e.startsAt<=Date.now()||!c||!e.interested.includes(id)||!effectiveCommunityPermissions(s,id,c).has('view'))return;
      }
      await directory.push.send(registration.token,id,alert.channel,alert.actor,pushOptions(registration,{kind:alert.kind??'message',until:alert.until}));
    })().catch(()=>{}));
  }
}
async function recipients(storage,server,channel,actor,ignoreBlocks=false){
  const result={};const author=await person(storage,actor);
  for(const id of Object.keys(server.members)){
    const allowed=effectiveCommunityPermissions(server,id,channel);
    if(!allowed.has('view')||!allowed.has('history'))continue;
    const user=await person(storage,id);
    if(!user||!ignoreBlocks&&(user.blocked.includes(actor)||author?.blocked.includes(id)))continue;
    result[id]={certificate:user.certificate,username:user.username,name:user.displayName??user.username};
  }
  return result;
}

const eventDue=(s,e)=>`community-event-due:${String(Math.max(0,e.startsAt-600000)).padStart(16,'0')}:${s.id}:${e.id}`;
async function eventCommand(storage,s,actor,data,now){
  s.events??={};
  const create=data.op==='event-create';
  if(!idPattern.test(data.event??'')||create&&s.events[data.event])throw fail('Invalid event');
  if(create&&Object.keys(s.events).length>=128)throw fail('Community event storage capacity reached',507);
  const e=create?{id:data.event,creator:actor,host:actor,interested:[],reminded:[],cancelled:false,description:''}:s.events[data.event];
  if(!e)throw fail('Event unavailable',404);
  const current=channelFor(s,create?data.channel:e.channel);requirePermission(s,actor,'view',current);
  if(data.op==='event-rsvp'){
    if(typeof data.interested!=='boolean'||e.cancelled||e.startsAt<=now)throw fail('This event is no longer accepting RSVPs',409);
    e.interested=data.interested?[...new Set([...e.interested,actor])]:e.interested.filter(id=>id!==actor);
    if(!data.interested)e.reminded=(e.reminded??[]).filter(id=>id!==actor);
  }else{
    if(create||e.creator!==actor)requirePermission(s,actor,'manageChannel',current);
    if(!create)await storage.delete(eventDue(s,e));
    if(data.op==='event-cancel')e.cancelled=true;
    else{
      const channel=channelFor(s,data.channel??e.channel);requirePermission(s,actor,'view',channel);requirePermission(s,actor,'manageChannel',channel);
      const startsAt=integer(data.startsAt??e.startsAt,now+60000,now+2*365*86400000);
      if(e.startsAt!==startsAt){e.reminded=[];e.interested=[...e.interested];}
      e.channel=channel.id;e.startsAt=startsAt;e.host=data.host??e.host;
      if(!s.members[e.host]||!effectiveCommunityPermissions(s,e.host,channel).has('view'))throw fail('Choose a host with channel access');
      e.name=text(data.name??e.name,80);e.description=text(data.description??e.description,2000,true,true);
      if(e.cancelled)throw fail('Cancelled events cannot be edited',409);
    }
  }
  s.events[e.id]=e;
  if(!e.cancelled&&e.interested.some(id=>!e.reminded.includes(id)))await storage.put(eventDue(s,e),{server:s.id,event:e.id});
  else await storage.delete(eventDue(s,e));
}

export async function communityEventReminders(directory,now=Date.now()){
  const storage=directory.ctx.storage,prefix='community-event-due:';
  const rows=await storage.list({prefix,limit:16});
  for(const [key,row]of rows){
    const due=Number(key.slice(prefix.length).split(':')[0]);if(due>now)break;
    await storage.delete(key);
    const s=await storage.get(`community:${row.server}`),e=s?.events?.[row.event],c=s?.channels[e?.channel];
    if(!s||s.deleted||!e||e.cancelled||e.startsAt<=now||!c||eventDue(s,e)!==key)continue;
    const ids=e.interested.filter(id=>!e.reminded.includes(id)&&effectiveCommunityPermissions(s,id,c).has('view'));
    e.reminded=[...new Set([...e.reminded,...ids])];await storage.put(`community:${s.id}`,s);
    wake(directory,ids,{server:s.id,channel:e.channel,id:e.id,actor:e.host,kind:'event',until:e.startsAt});
  }
  const next=await storage.list({prefix,limit:1});
  return next.size?Number(next.keys().next().value.slice(prefix.length).split(':')[0]):Infinity;
}

function channelFor(server,id){if(typeof id!=='string'||!idPattern.test(id)||!Object.hasOwn(server.channels,id))throw fail('Channel unavailable',404);const channel=server.channels[id];if(channel.deleted)throw fail('Channel unavailable',404);return channel;}
function revision(server,data){if(data.revision!==server.revision)throw fail('Community changed; refresh and try again',409);}
async function controlTarget(storage,server,channel,actor,id){
  if(!idPattern.test(id??''))throw fail('Invalid message target');
  const target=await storage.get(`community-message:${channel.id}:${id}`);
  if(!target||target.server&&target.server!==server.id||target.channel&&target.channel!==channel.id||target.action)throw fail('Message unavailable',404);
  if(!target.recipients.includes(actor)&&!effectiveCommunityPermissions(server,actor,channel).has('manageMessage'))throw fail('Message unavailable',403);
  return target;
}
function controlRecipients(roster,target,actor){
  // An edit must never reveal old private history to a later joiner.
  return Object.fromEntries(Object.entries(roster).filter(([id])=>id===actor||target.recipients.includes(id)));
}

export async function communityRequest(directory,user,data){
  const present=(s,actor)=>project(s,actor,user.capabilities?.includes('moderation-v1')===true);
  const storage=directory.ctx.storage,actor=user.id,now=Date.now();
  if(typeof data.op!=='string')throw fail('Invalid community operation');
  const discovery=await serverDiscovery(directory,user,data,person);
  if(discovery)return discovery;
  if(data.op==='sync'){
    fields(data,['version']);const servers=[],heads={},version=await storage.get(`community-version:${actor}`)??0;
    for(const id of await storage.get(`community-user:${actor}`)??[]){const s=await storage.get(`community:${id}`);if(!s||s.deleted||!s.members[actor])continue;if(data.version!==version)servers.push(present(s,actor));for(const [channel,sequence]of Object.entries(await storage.get(`community-heads:${actor}:${id}`)??{})){const c=s.channels[channel],p=c?effectiveCommunityPermissions(s,actor,c):new Set();if(p.has('view')&&p.has('history')){try{await bindExistingChannel(storage,s.id,channel);heads[channel]=sequence;}catch(error){if(error.status!==403)throw error;}}}}
    return {version,features:['controls-v1','media-v1','threads-v1','acceptance-v1','events-v1','onboarding-v1','expressions-v1','safety-v1','integrations-v1','discovery-v2','roles-v2','mentions-v1','animated-branding-v1','moderation-v1'],servers:data.version===version?null:servers,heads,receiptVersion:await storage.get(`community-receipt-version:${actor}`)??0};
  }
  if(data.op==='receipt-updates'){
    fields(data,['after']);const after=integer(data.after??0,0,Number.MAX_SAFE_INTEGER),prefix=`community-receipt-index:${actor}:`;
    const rows=await storage.list({prefix,start:`${prefix}${String(after+1).padStart(16,'0')}`,limit:32}),receipts=[];
    for(const row of rows.values()){const s=await storage.get(`community:${row.server}`),c=s?.channels[row.channel],p=c?effectiveCommunityPermissions(s,actor,c):new Set();if(p.has('view')&&p.has('history')){try{await bindExistingChannel(storage,s.id,c.id);receipts.push(row);}catch(error){if(error.status!==403)throw error;}}}
    return {receipts,cursor:Math.max(after,...[...rows.values()].map(r=>r.version)),more:rows.size===32};
  }
  if(data.op==='create'){
    fields(data,['id','name','description','public','template','discoverable','category','tags']);
    if(!idPattern.test(data.id??'')||typeof data.public!=='boolean'||!['gaming','friends','development','study','creative','custom'].includes(data.template))throw fail('Invalid community settings');
    const server={id:data.id,name:text(data.name,80),description:text(data.description??'',500,true),...discoveryMetadata({...data,discoverable:data.discoverable??data.public,category:data.category??({creative:'art',custom:'other'}[data.template]??data.template)}),owner:actor,revision:1,rules:'',rulesVersion:1,createdAt:now,members:{[actor]:{roles:[],rulesVersion:1,joinedAt:now,name:user.displayName??user.username,username:user.username}},banned:[],roles:{everyone:{id:'everyone',name:'Everyone',color:0xff929bad,position:0,allow:defaults,deny:[]}},categories:{},channels:{},audit:[]};
    const names={gaming:['general','minecraft','memes'],friends:['general','plans'],development:['general','development'],study:['general','study'],creative:['general','creations'],custom:['general']}[data.template];
    for(const name of names){const id=key();server.channels[id]={id,name,type:'text',topic:'',position:Object.keys(server.channels).length,category:null,slowMode:0,overrides:{}};}
    await storage.transaction(async tx=>{
      if(await tx.get(`community:${data.id}`))throw fail('Community identifier already exists',409);
      const total=await tx.get('community-count')??0,active=await activeServerCount(tx);if(active>=512)throw fail('Community host storage capacity reached',507);
      for(const channel of Object.keys(server.channels))await reserveChannel(tx,server.id,channel);
      await indexMember(tx,actor,server.id,true);audit(server,actor,'create');await tx.put(`community:${server.id}`,server);await tx.put('community-count',total+1);await tx.put('community-active-count',active+1);
      if(server.public)await tx.put('community-public',[...await tx.get('community-public')??[],server.id]);
    });
    wake(directory,[actor]);return {server:present(server,actor)};
  }
  if(data.op==='invite-preview'||data.op==='join'){
    fields(data,['invite','server','rulesVersion']);
    let invite=null;
    if(data.invite!==undefined){if(!idPattern.test(data.invite))throw fail('Invalid invite');invite=await storage.get(`community-invite:${data.invite}`);if(!invite||invite.expires<=now||invite.used>=invite.maxUses)throw fail('Invite expired or unavailable',404);}
    const serverId=invite?.server??data.server;
    if(!idPattern.test(serverId??''))throw fail('Invalid community');
    let result;
    await storage.transaction(async tx=>{
      const s=await tx.get(`community:${serverId}`);
      if(!s||s.deleted||(!s.public&&!invite)||s.banned.includes(actor))throw fail('Community unavailable',404);
      const owner=await person(tx,s.owner);if(!owner||owner.blocked.includes(actor)||user.blocked.includes(s.owner))throw fail('Community unavailable',404);
      if(invite){invite=await tx.get(`community-invite:${data.invite}`);if(!invite||invite.expires<=now||invite.used>=invite.maxUses||!s.members[invite.creator]||!effectiveCommunityPermissions(s,invite.creator).has('invite'))throw fail('Invite revoked or expired',404);}
      if(data.op==='invite-preview'){result={preview:{id:s.id,name:s.name,description:s.description,rules:s.rules,rulesVersion:s.rulesVersion}};return;}
      if(!user.capabilities?.includes('communities-v1'))throw fail('Update LoopChat before joining communities',426);
      if(!s.members[actor]){
        if(s.rules&&data.rulesVersion!==s.rulesVersion)throw fail('Review and accept the current community rules',409);
        s.members[actor]={roles:[],joinedAt:now,rulesVersion:s.rulesVersion,name:user.displayName??user.username,username:user.username};
        if(Buffer.byteLength(JSON.stringify(s.members),'utf8')>64*1024 || Buffer.byteLength(JSON.stringify(s),'utf8')>120*1024)throw fail('This server has reached its membership storage budget',507);
        await indexMember(tx,actor,s.id,true);s.revision++;audit(s,actor,'join');
        if(invite){invite.used++;await tx.put(`community-invite:${data.invite}`,invite);}
        await tx.put(`community:${s.id}`,s);for(const id of Object.keys(s.members))await bump(tx,id);
      }
      result={server:present(s,actor)};
    });
    if(data.op==='join')wake(directory,Object.keys(result.server.members));return result;
  }
  if(!idPattern.test(data.server??''))throw fail('Invalid community');
  if(data.op==='send-status'){
    // An author may reconcile a lost acceptance after losing channel access.
    // This returns no history, ciphertext, recipients or other user's status.
    fields(data,['server','channel','id','hash']);
    if(!idPattern.test(data.channel??'')||!idPattern.test(data.id??'')||! /^[a-f0-9]{64}$/.test(data.hash??''))throw fail('Invalid message acceptance lookup');
    const row=await storage.get(`community-message:${data.channel}:${data.id}`);
    const bound=row?.server===data.server||!row?.server&&await storage.get(`community-channel-owner:${data.channel}`)===data.server;
    if(!row||!bound||row.from!==actor||row.hash!==data.hash)return {accepted:false};
    return {accepted:true,sequence:row.sequence,receivedAt:row.receivedAt};
  }
  if(data.op.startsWith('word-')){
    const before=await storage.get(`community:${data.server}`);
    const result=await wordRequest(directory,actor,data,effectiveCommunityPermissions,{project:present,indexMember,removeMember:removeChannelMember,audit,budget:communityStorageBudget});
    if(result.changedMetadata){const ids=Object.keys(before?.members??{});for(const id of ids)await bump(storage,id);wake(directory,ids);}
    return result;
  }
  const server=await storage.get(`community:${data.server}`);
  if(!server||server.deleted||!server.members[actor])throw fail('Community unavailable',403);
  if(/^(safety-|report-|integration-|command-run$)/.test(data.op)){
    const answer=await serverSafetyRequest(directory,actor,data,effectiveCommunityPermissions,
      event=>communityRequest(directory,user,event));
    if(answer.changed){for(const id of Object.keys(server.members))await bump(storage,id);wake(directory,Object.keys(server.members));}
    return {...answer,...(answer.changed?{changedMetadata:true}:{})};
  }
  if(data.op.startsWith('expression-')){
    const {answer,changed}=await serverExpressionRequest(directory,actor,data,effectiveCommunityPermissions);
    if(changed){for(const id of Object.keys(server.members))await bump(storage,id);wake(directory,Object.keys(server.members));}
    return answer;
  }
  if(['channel','messages','send','ack','receipts'].includes(data.op)){
    channelFor(server,data.channel);await bindExistingChannel(storage,server.id,data.channel);
  }
  if(data.op==='get'){fields(data,['server']);return {server:present(server,actor)};}
  if(data.op==='audit'){fields(data,['server']);requirePermission(server,actor,'audit');return {entries:server.audit};}
  if(data.op==='channel'){
    fields(data,['server','channel','target','action']);const c=channelFor(server,data.channel);requirePermission(server,actor,'view',c);requirePermission(server,actor,'history',c);
    if(data.action!==undefined&&(!data.target||!['edit','delete','reaction','pin'].includes(data.action)))throw fail('Invalid control roster');
    let roster=await recipients(storage,server,c,actor,data.action==='delete');
    if(data.target!==undefined){const target=await controlTarget(storage,server,c,actor,data.target);roster=controlRecipients(roster,target,actor);}
    return {server:server.id,revision:server.revision,channel:{...c,permissions:[...effectiveCommunityPermissions(server,actor,c)]},recipients:roster};
  }
  if(data.op==='messages'){
    fields(data,['server','channel','after']);const c=channelFor(server,data.channel);requirePermission(server,actor,'view',c);requirePermission(server,actor,'history',c);const after=integer(data.after??0,0,Number.MAX_SAFE_INTEGER);
    const prefix=`community-inbox:${actor}:${c.id}:`,rows=await storage.list({prefix,start:`${prefix}${String(after+1).padStart(16,'0')}`,limit:32});
    const messages=[];
    for(const row of rows.values()){
      if(row.server&&row.server!==server.id||row.channel&&row.channel!==c.id)continue;
      if(row.action!=='delete'&&user.blocked.includes(row.from))continue;
      const author=await person(storage,row.from);if(row.action!=='delete'&&author?.blocked.includes(actor))continue;
      messages.push({...row,certificate:row.certificate,name:author?(author.displayName??author.username):'Deleted user'});
    }
    return {messages,cursor:Math.max(after,...[...rows.values()].map(r=>r.sequence)),more:rows.size===32};
  }
  if(data.op==='send'){
    fields(data,['server','channel','revision','id','envelopes','action','target','attachment','voice','command','mentions','wordVersion']);const c=channelFor(server,data.channel);
    requirePermission(server,actor,'view',c);requirePermission(server,actor,'history',c);
    const action=data.action??null;
    if(data.command!==undefined&&action!==null)throw fail('Commands must be new messages');
    validateCommand(server,c,data.command,effectiveCommunityPermissions);
    if(action!==null&&!['edit','delete','reaction','pin'].includes(action)||action===null&&data.target!==undefined)throw fail('Invalid message action');
    if(action===null)requirePermission(server,actor,'send',c);
    if(!['text','announcement'].includes(c.type))throw fail('This channel does not accept text messages');
    if(!idPattern.test(data.id??'')||!data.envelopes||typeof data.envelopes!=='object'||Array.isArray(data.envelopes))throw fail('Invalid encrypted community message');
    if(data.attachment!==undefined&&(!idPattern.test(data.attachment)||action!==null)||data.voice!==undefined&&(typeof data.voice!=='boolean'||!data.attachment))throw fail('Invalid attachment message');
    const hash=communityMessageHash(data);
    const previous=await storage.get(`community-message:${c.id}:${data.id}`);
    if(previous){if(previous.server&&previous.server!==server.id||previous.from!==actor||previous.hash!==hash)throw fail('Message identifier occupied',409);return {ok:true,sequence:previous.sequence,receivedAt:previous.receivedAt};}
    if(action===null||action==='edit')requireWordVersion(server,data);
    let target=null;
    if(action!==null){
      target=await controlTarget(storage,server,c,actor,data.target);
      if(target.deletedAt)throw fail('Message was already removed',410);
      if(action==='edit'){requirePermission(server,actor,'send',c);if(target.from!==actor)throw fail('Only the sender can edit this message',403);}
      if(action==='delete'&&target.from!==actor)requirePermission(server,actor,'manageMessage',c);
      if(action==='reaction')requirePermission(server,actor,'react',c);
      if(action==='pin')requirePermission(server,actor,'pin',c);
    }
    revision(server,data);let roster=await recipients(storage,server,c,actor,action==='delete');
    if(target)roster=controlRecipients(roster,target,actor);
    const ids=Object.keys(roster).sort();
    if(action!==null&&data.mentions!==undefined)throw fail('Control events cannot ping members');
    const mentionRecipients=resolveMentions(data.mentions,server,c,actor,roster,effectiveCommunityPermissions(server,actor,c),id=>(directory.ctx.getWebSockets?.(`event:${id}`)??[]).length>0);
    if(data.command&&!ids.includes(data.command.member))throw fail('Command recipient unavailable',403);
    let fileLeases,attachmentLease;
    if(data.attachment){
      requirePermission(server,actor,'upload',c);if(data.voice===true)requirePermission(server,actor,'voiceMessage',c);
      fileLeases=await storage.get('file-leases')??{};attachmentLease=fileLeases[data.attachment];
      if(!attachmentLease||attachmentLease.cancelled||attachmentLease.owner!==actor||!attachmentLease.complete||attachmentLease.until<=now||attachmentLease.community?.server!==server.id||attachmentLease.community?.channel!==c.id||!!attachmentLease.community.voice!==(data.voice===true)||attachmentLease.message&&attachmentLease.message!==data.id)throw fail('Attachment is not ready in this channel',409);
      if(ids.some(id=>id!==actor&&!attachmentLease.recipients?.includes(id)))throw fail('Channel attachment recipients changed; refresh before sending',409);
    }
    if(JSON.stringify(ids)!==JSON.stringify(Object.keys(data.envelopes).sort()))throw fail('Channel membership changed; refresh before sending',409);
    let bytes=0;
    for(const envelope of Object.values(data.envelopes)){if(typeof envelope!=='string'||envelope.length>49152||! /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(envelope))throw fail('Invalid encrypted community envelope');bytes+=envelope.length;}
    if(bytes>2*1024*1024)throw fail('Encrypted fan-out exceeds the request resource budget',413);
    const followed=action===null&&c.parent&&!c.members.includes(actor);
    if(followed){c.members.push(actor);server.revision++;}
    const sequence=(await storage.get(`community-sequence:${c.id}`)??0)+1;
    const last=await storage.get(`community-slow:${c.id}:${actor}`)??0;
    if(action===null&&c.slowMode&&now-last<c.slowMode*1000&&actor!==server.owner&&!effectiveCommunityPermissions(server,actor,c).has('manageMessage'))throw fail('Slow mode: wait before sending again',429);
    const actionFields=target?{action,target:target.id,targetAuthor:target.from}:data.attachment?{attachment:data.attachment,voice:data.voice===true}:{};
    const inboxes=Object.fromEntries(ids.map(id=>[id,{server:server.id,channel:c.id,id:data.id,from:actor,certificate:user.certificate,sequence,receivedAt:now,...(data.mentions?{mentions:data.mentions,mentionRecipients}:{}),...actionFields,envelope:data.envelopes[id]}]));
    // Charge ciphertext, certificate fan-out and a bounded receipt reserve.
    // This is a host resource budget, never a silently dropped message.
    const storageBytes=Buffer.byteLength(JSON.stringify(inboxes))+16*1024;
    const row={server:server.id,channel:c.id,id:data.id,from:actor,sequence,receivedAt:now,hash,...(data.command?{command:data.command}:{}),delivered:{},read:{},recipients:ids,storageBytes,...actionFields};
    await storage.transaction(async tx=>{
      if(action===null)await enforceBurst(tx,server,actor,c.id,now);
      const used=await tx.get('community-storage-bytes')??0;
      if(used+storageBytes>communityStorageBudget)throw fail('Community host storage is full. Ask the owner to remove unused channels.',507);
      await tx.put('community-storage-bytes',used+storageBytes);
      if(followed){await tx.put(`community:${server.id}`,server);for(const id of Object.keys(server.members))await bump(tx,id);}
      if(attachmentLease){attachmentLease.message=data.id;await tx.put('file-leases',fileLeases);}
      await tx.put(`community-message:${c.id}:${data.id}`,row);await tx.put(`community-sequence:${c.id}`,sequence);
      if(action===null){await tx.put(`community-directory-active:${server.id}`,now);await tx.put(`community-slow:${c.id}:${actor}`,now);await integrationEvent(tx,server,row);}
      if(action==='delete')await tx.put(`community-message:${c.id}:${target.id}`,{...target,deletedAt:now});
      for(const id of ids){await tx.put(`community-inbox:${id}:${c.id}:${String(sequence).padStart(16,'0')}`,inboxes[id]);const k=`community-heads:${id}:${server.id}`,heads=await tx.get(k)??{};heads[c.id]=sequence;await tx.put(k,heads);}
    });
    // Followers receive alerts; other authorized members can still read public
    // threads without being subscribed to every conversation in the server.
    wake(directory,ids.filter(id=>id!==actor),action===null?{channel:c.id,id:data.id,actor}:null,c.parent?c.members:null);
    return {ok:true,sequence,receivedAt:now,changedMetadata:!!followed};
  }
  if(data.op==='ack'||data.op==='receipts'){
    fields(data,['server','channel','ids','read']);const c=channelFor(server,data.channel);requirePermission(server,actor,'view',c);requirePermission(server,actor,'history',c);
    if(!Array.isArray(data.ids)||data.ids.length>32||data.ids.some(id=>!idPattern.test(id))||(data.read!==undefined&&typeof data.read!=='boolean'))throw fail('Invalid receipt batch');
    const receipts={};const authors=new Set();
    await storage.transaction(async tx=>{
      for(const id of data.ids){const k=`community-message:${c.id}:${id}`,row=await tx.get(k);if(!row||row.server&&row.server!==server.id||!row.recipients.includes(actor))continue;
        if(data.op==='ack'){const changed=!row.delivered[actor]||data.read===true&&!row.read[actor];row.delivered[actor]??=now;if(data.read===true)row.read[actor]??=now;if(changed){const versionKey=`community-receipt-version:${row.from}`,version=(await tx.get(versionKey)??0)+1,prefix=`community-receipt-index:${row.from}:`;if(row.receiptVersion)await tx.delete(`${prefix}${String(row.receiptVersion).padStart(16,'0')}`);row.receiptVersion=version;await tx.put(k,row);await tx.put(versionKey,version);await tx.put(`${prefix}${String(version).padStart(16,'0')}`,{server:server.id,channel:c.id,id,version,recipients:row.recipients,delivered:row.delivered,read:row.read});authors.add(row.from);}}
        if(row.from===actor)receipts[id]={delivered:row.delivered,read:row.read,recipients:row.recipients};
      }
    });
    if(data.op==='ack')wake(directory,[...authors]);return {ok:true,receipts};
  }
  const allowed={
    'branding-set':['icon','banner','iconAnimation','bannerAnimation'],
    'onboarding-set':['recommended','roles'],'onboarding-choose':['roles','rulesVersion'],
    'event-create':['event','name','description','channel','host','startsAt'],
    'event-edit':['event','name','description','channel','host','startsAt'],
    'event-cancel':['event'],'event-rsvp':['event','interested'],
    'thread-create':['channel','parent','source','name','private','members','tags'],
    'thread-edit':['channel','name','closed','tags','members'],'thread-follow':['channel','follow'],'thread-delete':['channel'],
    'edit':['name','description','public','rules','discoverable','category','tags'], 'channel-create':['channel','name','type','category','overrides','topic','slowMode','userLimit'],
    'channel-edit':['channel','name','topic','position','category','slowMode','overrides','userLimit'], 'channel-delete':['channel'],
    'category-set':['category','name','position'], 'category-delete':['category'],
    'role-set':['role','name','color','position','allow','deny','description','icon','mentionable','hoist'], 'role-delete':['role'], 'member-roles':['member','roles'],
    'nickname':['nickname','member'], 'invite':['maxUses','expiresIn'], 'invite-revoke':['invite'],
    'kick':['member'],'ban':['member'],'unban':['member'],'timeout':['member','until'],
    'transfer':['member'],'leave':[],'delete':[],'rules-accept':['rulesVersion'],
  };
  if(!Object.hasOwn(allowed,data.op))throw fail('Unknown community operation');fields(data,['server','revision',...allowed[data.op]]);
  let output;
  await storage.transaction(async tx=>{
    const s=await tx.get(`community:${server.id}`);revision(s,data);const previousMembers=Object.keys(s.members),previousMetadataBytes=Buffer.byteLength(JSON.stringify(s));
    switch(data.op){
      case 'branding-set':{
        requirePermission(s,actor,'manageServer');
        if(data.icon===undefined&&data.banner===undefined&&data.iconAnimation===undefined&&data.bannerAnimation===undefined)throw fail('Choose a server image');
        s.branding??={};
        for(const kind of ['icon','banner'])if(data[kind]!==undefined){const value=serverBrandImage(data[kind],kind);if(value===null)delete s.branding[kind];else s.branding[kind]=value;}
        s.brandingAnimations??={};
        for(const kind of ['icon','banner']){if(data[kind]===null)delete s.brandingAnimations[kind];const field=kind+'Animation';if(data[field]!==undefined){const value=serverBrandAnimation(data[field],kind);if(value===null)delete s.brandingAnimations[kind];else {if(!s.branding[kind])throw fail('Choose a static fallback first');s.brandingAnimations[kind]=value;}}}
        break;
      }
      case 'onboarding-set':{
        requirePermission(s,actor,'manageServer');
        if(!Array.isArray(data.recommended)||data.recommended.length>64||new Set(data.recommended).size!==data.recommended.length||data.recommended.some(id=>!s.channels[id]))throw fail('Choose existing recommended channels');
        if(!Array.isArray(data.roles)||data.roles.length>32||new Set(data.roles).size!==data.roles.length||data.roles.some(id=>!safeOptionalRole(s,id)||s.roles[id].position>=topRole(s,actor)))throw fail('Optional roles must not grant administrative powers',403);
        for(const id of data.roles)s.roles[id].selfAssignable=true;
        s.onboarding={recommended:data.recommended,roles:data.roles};break;
      }
      case 'onboarding-choose':{
        const choices=s.onboarding?.roles??[];
        if(!Array.isArray(data.roles)||data.roles.length>32||new Set(data.roles).size!==data.roles.length||data.roles.some(id=>!choices.includes(id)||!safeOptionalRole(s,id)))throw fail('Choose only the available optional roles',403);
        if(s.rules&&s.members[actor].rulesVersion!==s.rulesVersion&&data.rulesVersion!==s.rulesVersion)throw fail('Review and accept the current community rules',409);
        if(data.rulesVersion!==undefined){if(data.rulesVersion!==s.rulesVersion)throw fail('Community rules changed',409);s.members[actor].rulesVersion=s.rulesVersion;}
        const roles=[...s.members[actor].roles.filter(id=>!s.roles[id]?.selfAssignable&&!choices.includes(id)),...data.roles];
        if(roles.length>32)throw fail('Assigned-role storage capacity reached; ask a moderator for help',507);
        s.members[actor].roles=roles;break;
      }
      case 'event-create':case 'event-edit':case 'event-cancel':case 'event-rsvp':await eventCommand(tx,s,actor,data,now);break;
      case 'thread-create':{
        const parent=channelFor(s,data.parent);
        requirePermission(s,actor,'view',parent);requirePermission(s,actor,'history',parent);requirePermission(s,actor,'createThread',parent);
        if(parent.parent||!['text','announcement','forum'].includes(parent.type)||!idPattern.test(data.channel??'')||s.channels[data.channel]||typeof data.private!=='boolean')throw fail('Invalid thread');
        if(Object.keys(s.channels).length>=256)throw fail('Community thread storage capacity reached',507);
        if(parent.type!=='forum'){const source=await controlTarget(tx,s,parent,actor,data.source);if(source.deletedAt)throw fail('Message was removed',410);}
        else if(data.source!==undefined)throw fail('Forum posts do not reference another message');
        const members=data.members??[];
        if(!Array.isArray(members)||members.length>63||new Set(members).size!==members.length||members.some(id=>!identityPattern.test(id)||!effectiveCommunityPermissions(s,id,parent).has('view')||!effectiveCommunityPermissions(s,id,parent).has('history')))throw fail('Invalid thread members');
        const tags=data.tags??[];
        if(!Array.isArray(tags)||tags.length>8||tags.some(tag=>typeof tag!=='string'||!tag.trim()||tag.length>24)||new Set(tags).size!==tags.length)throw fail('Invalid forum tags');
        await reserveChannel(tx,s.id,data.channel);
        s.channels[data.channel]={id:data.channel,name:text(data.name,80),type:'text',parent:parent.id,creator:actor,threadPrivate:data.private,members:[...new Set([actor,...members])],closed:false,tags:tags.map(tag=>text(tag,24)),createdAt:now,...(data.source?{source:data.source}:{}),topic:'',position:Object.keys(s.channels).length,category:null,slowMode:parent.slowMode,overrides:{}};
        break;
      }
      case 'thread-edit':case 'thread-delete':{
        const c=channelFor(s,data.channel);
        requirePermission(s,actor,'view',c);requirePermission(s,actor,'history',c);
        if(!c.parent||c.creator!==actor&&!effectiveCommunityPermissions(s,actor,c).has('manageThread'))throw fail('Only the creator or a thread moderator can change this thread',403);
        if(data.op==='thread-delete'){await queueChannelGarbage(tx,s.id,c.id);delete s.channels[c.id];break;}
        if(data.name!==undefined)c.name=text(data.name,80);
        if(data.closed!==undefined){if(typeof data.closed!=='boolean')throw fail('Invalid thread state');c.closed=data.closed;}
        if(data.tags!==undefined){if(!Array.isArray(data.tags)||data.tags.length>8||new Set(data.tags).size!==data.tags.length)throw fail('Invalid forum tags');c.tags=data.tags.map(tag=>text(tag,24));}
        if(data.members!==undefined){
          const parent=s.channels[c.parent];
          if(!Array.isArray(data.members)||data.members.length>63||new Set(data.members).size!==data.members.length||data.members.some(id=>!identityPattern.test(id)||!effectiveCommunityPermissions(s,id,parent).has('view')||!effectiveCommunityPermissions(s,id,parent).has('history')))throw fail('Invalid thread members');
          c.members=[...new Set([actor,...data.members,...(s.members[c.creator]?[c.creator]:[])])];
        }
        break;
      }
      case 'thread-follow':{
        const c=channelFor(s,data.channel);requirePermission(s,actor,'view',c);requirePermission(s,actor,'history',c);
        if(!c.parent||typeof data.follow!=='boolean'||c.threadPrivate)throw fail('Use thread membership controls for private threads');
        c.members=data.follow?[...new Set([...c.members,actor])]:c.members.filter(id=>id!==actor);break;
      }
      case 'edit':
        requirePermission(s,actor,'manageServer');
        if(data.name!==undefined)s.name=text(data.name,80);
        if(data.description!==undefined)s.description=text(data.description,500,true);
        if(data.rules!==undefined){s.rules=text(data.rules,4096,true,true);s.rulesVersion++;s.members[s.owner].rulesVersion=s.rulesVersion;}
        Object.assign(s,discoveryMetadata(data,s));let publicIds=(await tx.get('community-public')??[]).filter(id=>id!==s.id);if(s.public&&s.discoverable)publicIds.push(s.id);await tx.put('community-public',publicIds);break;
      case 'category-set':requirePermission(s,actor,'manageChannel');if(!idPattern.test(data.category??'')||Object.keys(s.categories).length>=32&&!s.categories[data.category])throw fail('Category capacity reached');s.categories[data.category]={id:data.category,name:text(data.name,80),position:integer(data.position??0,0,9999)};break;
      case 'category-delete':requirePermission(s,actor,'manageChannel');if(!s.categories[data.category])throw fail('Category unavailable',404);delete s.categories[data.category];for(const c of Object.values(s.channels))if(c.category===data.category)c.category=null;break;
      case 'channel-create':case 'channel-edit':{
        requirePermission(s,actor,'manageChannel');const creating=data.op==='channel-create';
        if(!idPattern.test(data.channel??'')||creating&&s.channels[data.channel])throw fail('Invalid channel identifier');
        if(creating&&(Object.keys(s.channels).length>=256||Object.values(s.channels).filter(c=>!c.parent).length>=64))throw fail('Community channel storage capacity reached',507);
        if(creating)await reserveChannel(tx,s.id,data.channel);
        const c=creating?{id:data.channel,type:data.type??'text',name:'',topic:'',position:Object.keys(s.channels).length,category:null,slowMode:0,overrides:{}}:channelFor(s,data.channel);
        if(!['text','announcement','voice','forum','stage'].includes(c.type))throw fail('Invalid channel type');
        if(data.name!==undefined)c.name=text(data.name,80);if(!c.name)throw fail('Name the channel');
        if(data.topic!==undefined)c.topic=text(data.topic,500,true);
        if(data.position!==undefined)c.position=integer(data.position,0,9999);
        if(data.category!==undefined){if(data.category!==null&&!s.categories[data.category])throw fail('Unknown category');c.category=data.category;}
        if(data.slowMode!==undefined)c.slowMode=integer(data.slowMode,0,21600);
        if(data.userLimit!==undefined){if(!['voice','stage'].includes(c.type))throw fail('Member limits belong to voice channels');c.userLimit=integer(data.userLimit,0,64);}
        if(data.overrides!==undefined){if(!data.overrides||Array.isArray(data.overrides)||Object.keys(data.overrides).length>128)throw fail('Invalid channel overrides');const overrides={};for(const [id,value]of Object.entries(data.overrides)){if(id!=='everyone'&&!s.roles[id]&&!s.members[id])throw fail('Unknown permission subject');overrides[id]=override(value);}c.overrides=overrides;}
        s.channels[c.id]=c;break;
      }
      case 'channel-delete':requirePermission(s,actor,'manageChannel');channelFor(s,data.channel);for(const c of Object.values(s.channels).filter(c=>c.id===data.channel||c.parent===data.channel)){await queueChannelGarbage(tx,s.id,c.id);delete s.channels[c.id];}break;
      case 'role-set':{
        if(!user.capabilities?.includes('moderation-v1')&&[...(s.roles[data.role]?.allow??[]),...(s.roles[data.role]?.deny??[])].some(p=>['timeout','manageNickname'].includes(p)))throw fail('Update LoopChat before editing this moderation role.',426);
        requirePermission(s,actor,'manageRole');if(data.role!=='everyone'&&!idPattern.test(data.role??''))throw fail('Invalid role');
        if(Object.keys(s.roles).length>=64&&!s.roles[data.role])throw fail('Role capacity reached',507);
        const position=data.role==='everyone'?0:integer(data.position,1,9999);
        if(actor!==s.owner&&(data.role==='everyone'||position>=topRole(s,actor)||(s.roles[data.role]?.position??0)>=topRole(s,actor)))throw fail('Cannot manage this role',403);
        const allow=permissions(data.allow),deny=permissions(data.deny??[]),mine=effectiveCommunityPermissions(s,actor);
        if(actor!==s.owner&&allow.some(p=>!mine.has(p)))throw fail('Cannot grant permissions you do not have',403);
        const previous=s.roles[data.role]??{};
        for(const field of ['mentionable','hoist'])if(data[field]!==undefined&&typeof data[field]!=='boolean')throw fail('Invalid role setting');
        s.roles[data.role]={id:data.role,name:text(data.name,48),color:integer(data.color??0xff929bad,0xff000000,0xffffffff),position,allow,deny,
          description:text(data.description??previous.description??'',240,true),icon:text(data.icon??previous.icon??'',32,true),
          mentionable:data.mentionable??previous.mentionable??false,hoist:data.hoist??previous.hoist??false,...(previous.selfAssignable?{selfAssignable:true}:{})};break;
      }
      case 'role-delete':requirePermission(s,actor,'manageRole');if(data.role==='everyone'||!s.roles[data.role]||s.roles[data.role].position>=topRole(s,actor))throw fail('Cannot delete this role',403);delete s.roles[data.role];for(const m of Object.values(s.members))m.roles=m.roles.filter(id=>id!==data.role);for(const c of Object.values(s.channels))delete c.overrides[data.role];break;
      case 'member-roles':{
        requirePermission(s,actor,'manageRole');if(!s.members[data.member]||data.member===s.owner||data.member===actor||topRole(s,data.member)>=topRole(s,actor))throw fail('Cannot manage this member',403);
        const mine=effectiveCommunityPermissions(s,actor);
        if(!Array.isArray(data.roles)||new Set(data.roles).size!==data.roles.length||data.roles.length>32||data.roles.some(id=>id==='everyone'||!s.roles[id]||s.roles[id].position>=topRole(s,actor)||actor!==s.owner&&s.roles[id].allow.some(p=>!mine.has(p))))throw fail('Invalid role assignment',403);s.members[data.member].roles=[...data.roles];break;
      }
      case 'nickname':{const target=data.member??actor;requirePermission(s,actor,'manageNickname');if(target!==actor)moderate(s,actor,target,'manageNickname');s.members[target].nickname=text(data.nickname,48,true);break;}
      case 'rules-accept':if(data.rulesVersion!==s.rulesVersion)throw fail('Community rules changed',409);s.members[actor].rulesVersion=s.rulesVersion;break;
      case 'invite':{
        requirePermission(s,actor,'invite');const id=key(),invite={server:s.id,creator:actor,maxUses:integer(data.maxUses??10,1,100),used:0,expires:now+integer(data.expiresIn??86400,60,604800)*1000};
        const invites=Object.keys(s.invites??{});if(invites.length>=64)throw fail('Revoke an old invite before creating more',507);s.invites??={};s.invites[id]=true;await tx.put(`community-invite:${id}`,invite);output={invite:id,expires:invite.expires};break;
      }
      case 'invite-revoke':requirePermission(s,actor,'invite');if(!s.invites?.[data.invite])throw fail('Invite unavailable',404);await tx.delete(`community-invite:${data.invite}`);delete s.invites[data.invite];break;
      case 'kick':case 'ban':moderate(s,actor,data.member,data.op);if(data.op==='ban'&&s.banned.length>=512)throw fail('Ban-list storage capacity reached',507);delete s.members[data.member];removeChannelMember(s,data.member);if(data.op==='ban')s.banned.push(data.member);await indexMember(tx,data.member,s.id,false);break;
      case 'unban':requirePermission(s,actor,'ban');if(!identityPattern.test(data.member??''))throw fail('Invalid member');s.banned=s.banned.filter(id=>id!==data.member);break;
      case 'timeout':moderate(s,actor,data.member,'timeout');s.members[data.member].timeoutUntil=integer(data.until,0,now+28*86400000);break;
      case 'transfer':if(s.owner!==actor||!s.members[data.member]||s.integrations?.[data.member]||data.member===actor)throw fail('Only the owner can transfer ownership to another current member',403);s.owner=data.member;break;
      case 'leave':if(s.owner===actor)throw fail('Transfer ownership or delete the community before leaving',409);delete s.members[actor];removeChannelMember(s,actor);await indexMember(tx,actor,s.id,false);break;
      case 'delete':if(s.owner!==actor)throw fail('Only the owner can delete a community',403);s.deleted=true;await tx.put(`community-word-gc:${s.id}`,s.id);for(const c of Object.keys(s.channels))await queueChannelGarbage(tx,s.id,c);for(const id of previousMembers)await indexMember(tx,id,s.id,false);await tx.put('community-public',(await tx.get('community-public')??[]).filter(id=>id!==s.id));break;
    }
    if(s.onboarding){
      s.onboarding.roles=s.onboarding.roles.filter(id=>s.roles[id]);
      s.onboarding.recommended=s.onboarding.recommended.filter(id=>s.channels[id]);
    }
    if(Object.keys(s.roles).some(id=>s.roles[id].selfAssignable&&!safeOptionalRole(s,id)))throw fail('Optional roles cannot gain administrative powers; create a separate moderator role',403);
    for(const [id,e]of Object.entries(s.events??{}))if(s.deleted||!s.channels[e.channel]){await tx.delete(eventDue(s,e));delete s.events[id];}
    s.revision++;audit(s,actor,data.op,data.member??data.channel??data.role??data.event);
    if(s.deleted){await tx.put('community-active-count',Math.max(0,await activeServerCount(tx)-1));await retireServerExpressions(tx,s.id);}
    if(!s.deleted&&Buffer.byteLength(JSON.stringify(s))>120*1024&&Buffer.byteLength(JSON.stringify(s))>previousMetadataBytes)throw fail('Server metadata storage capacity reached. Remove an unused channel, role or image first.',507);
    await tx.put(`community:${s.id}`,s);for(const id of new Set([...previousMembers,...Object.keys(s.members)]))await bump(tx,id);
    output={...output,...(s.members[actor]&&!s.deleted?{server:present(s,actor)}:{removed:s.id}),notify:[...new Set([...previousMembers,...Object.keys(s.members)])]};
  });
  if(['channel-delete','thread-delete','delete'].includes(data.op))await directory.scheduleExpiry(now+1000);
  if(data.op.startsWith('event-')){
    const next=await storage.list({prefix:'community-event-due:',limit:1});
    if(next.size)await directory.scheduleExpiry(Math.max(now+1000,Number(next.keys().next().value.split(':')[1])));
  }
  wake(directory,output.notify);delete output.notify;return output;
}

export async function removeCommunityAccount(storage,id){
  for(const serverId of await storage.get(`community-user:${id}`)??[]){
    const s=await storage.get(`community:${serverId}`);if(!s)continue;
    if(s.owner===id){await storage.put(`community-word-gc:${s.id}`,s.id);if(!s.deleted)await storage.put('community-active-count',Math.max(0,await activeServerCount(storage)-1));s.deleted=true;for(const c of Object.keys(s.channels))await queueChannelGarbage(storage,s.id,c);for(const member of Object.keys(s.members))await indexMember(storage,member,s.id,false);await storage.put('community-public',(await storage.get('community-public')??[]).filter(x=>x!==s.id));}
    if(s.deleted)await retireServerExpressions(storage,s.id);
    delete s.members[id];removeChannelMember(s,id);s.revision++;await storage.put(`community:${s.id}`,s);for(const member of Object.keys(s.members))await bump(storage,member);
  }
  await storage.delete(`community-user:${id}`);
}
