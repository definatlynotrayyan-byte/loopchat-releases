import {randomBytes} from 'node:crypto';
import {reenter} from './reentry.mjs';
import {effectiveCommunityPermissions,mayModerateCommunity} from './communities.mjs';
import {LiveKitService} from './livekit.mjs';
import {pushOptions} from './push_registration.mjs';

const id=/^[a-f0-9]{64}$/,short=/^[A-Za-z0-9_-]{24}$/;
const key=()=>randomBytes(18).toString('base64url');
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const seconds=()=>Math.floor(Date.now()/1000);
const clone=value=>structuredClone(value);
async function person(storage,identity){const name=await storage.get(`identity:${identity}`);return name?await storage.get(`user:${name}`):null;}
function fields(data,allowed){if(!data||Object.keys(data).some(k=>!['op',...allowed].includes(k)))throw fail('Invalid call request');}
function wake(service,identities){for(const identity of new Set(identities))for(const ws of service.ctx.getWebSockets?.(`event:${identity}`)??[])try{ws.send(JSON.stringify({account:identity,kind:'call'}));}catch{}}
async function friends(storage,a,b){
  if(!a||!b||a.blocked.includes(b.id)||b.blocked.includes(a.id))return false;
  for(const request of a.requests){const r=await storage.get(`request:${request}`);if(r?.status==='accepted'&&[r.from,r.to].includes(a.id)&&[r.from,r.to].includes(b.id))return true;}
  return false;
}
function context(data){
  if(!data||!['direct','group','channel'].includes(data.kind))throw fail('Invalid call destination');
  if(data.kind==='direct'&&!id.test(data.peer??'')||data.kind==='group'&&!short.test(data.group??'')||data.kind==='channel'&&(!short.test(data.server??'')||!short.test(data.channel??'')))throw fail('Invalid call destination');
  if(Object.keys(data).some(k=>!({direct:['kind','peer'],group:['kind','group'],channel:['kind','server','channel']}[data.kind]).includes(k)))throw fail('Invalid call destination');
  return clone(data);
}

/** Always consults current authority, never client rosters or stale call tokens. */
export async function mediaAuthority(storage,call,actor){
  const user=await person(storage,actor);if(!user||await storage.get(`deleted:${actor}`))throw fail('Call unavailable',403);
  const destination=call.context;
  let members,permissions=new Set(['connect','speak','video','screen','react','soundboard']),moderator=false,stage=false;
  if(destination.kind==='direct'){
    if(!call.invited.includes(actor)||call.invited.length!==2)throw fail('Call unavailable',403);
    const peer=await person(storage,call.invited.find(v=>v!==actor));
    if(!await friends(storage,user,peer))throw fail('Calls require an accepted, unblocked friendship',403);
    members=call.invited;
  }else if(destination.kind==='group'){
    const group=await storage.get(`group:${destination.group}`);
    if(!group||group.deleted||!group.members.includes(actor))throw fail('You are no longer in this group',403);
    members=group.members;moderator=actor===group.owner||group.admins.includes(actor);
  }else{
    const server=await storage.get(`community:${destination.server}`),channel=server?.channels[destination.channel];
    if(!server||!channel||!['voice','stage'].includes(channel.type))throw fail('Voice channel unavailable',403);
    stage=channel.type==='stage';
    permissions=effectiveCommunityPermissions(server,actor,channel);
    if(!permissions.has('view')||!permissions.has('connect'))throw fail('You cannot join this voice channel',403);
    members=Object.keys(server.members).filter(identity=>{const p=effectiveCommunityPermissions(server,identity,channel);return p.has('view')&&p.has('connect');});
    moderator=permissions.has('mute')||permissions.has('move')||permissions.has('manageChannel')||actor===server.owner;
    if(stage&&actor!==server.owner&&!permissions.has('manageChannel')&&!call.speakers?.includes(actor))permissions=new Set([...permissions].filter(p=>!['speak','video','screen'].includes(p)));
  }
  for(const identity of Object.keys(call.joined??{})){
    if(identity===actor)continue;
    const other=await person(storage,identity);
    if(other&&(user.blocked.includes(identity)||other.blocked.includes(actor)))throw fail('A blocked account is in this call',403);
  }
  return {user,members,permissions,moderator,stage};
}
function grantFor(call,actor,authority){
  const settings=call.moderation?.[actor]??{},p=authority.permissions;
  const sources=[];
  if(p.has('speak')&&!settings.muted&&!settings.deafened)sources.push('microphone');
  if(p.has('video')&&!settings.deafened)sources.push('camera');
  if(p.has('screen')&&!settings.deafened)sources.push('screen_share','screen_share_audio');
  return {roomJoin:true,room:call.room,canSubscribe:!settings.deafened,canPublish:sources.length>0,canPublishSources:sources,canPublishData:!settings.deafened&&(p.has('react')||!settings.muted&&p.has('soundboard')),canUpdateOwnMetadata:false};
}
function dataCapabilities(call,actor,authority){const settings=call.moderation?.[actor]??{};return {v:1,call:call.id,react:!settings.deafened&&authority.permissions.has('react'),sound:!settings.deafened&&!settings.muted&&authority.permissions.has('soundboard')};}
function grantSignature(call,actor,authority){return JSON.stringify({video:grantFor(call,actor,authority),data:dataCapabilities(call,actor,authority)});}
function project(call,actor){return {id:call.id,context:call.context,owner:call.owner,createdAt:call.createdAt,ended:!!call.ended,expires:call.expires,invited:call.invited,declined:call.declined,joined:Object.keys(call.joined),moderation:call.moderation??{},speakers:[...new Set([...(call.speakers??[]),...Object.entries(call.joined).filter(([,row])=>row.stageRole==='speaker').map(([id])=>id)])].filter(id=>call.invited.includes(id)),raised:call.raised??[],stage:call.stage===true,needsRejoin:(call.rejoin?.[actor]?.until??0)>Date.now(),revision:call.revision,incoming:call.context.kind!=='channel'&&call.owner!==actor&&!call.joined[actor]&&!call.declined.includes(actor),security:'transport-encrypted'};}

export class MediaService {
  constructor(directory,provider){this.directory=directory;this.provider=provider??new LiveKitService(directory.env);this.running=null;this.dirty=false;}
  get storage(){return this.directory.ctx.storage;}
  async read(callId){const c=await this.storage.get(`media-call:${callId}`);if(!c||c.ended||c.expires<Date.now())throw fail('This call has ended',410);return c;}
  async save(call){await this.storage.put(`media-call:${call.id}`,call);wake(this.directory,[...call.invited,...Object.keys(call.joined)]);if(call.ended)await this.stopRinging(call);}
  async stopRinging(call,actors=call.invited){
    if(call.context.kind==='channel'||call.createdAt+60000<=Date.now())return;
    const chat=call.context.kind==='direct'?call.owner:call.context.group;
    for(const actor of new Set(actors)){
      if(actor===call.owner)continue;
      const hint={account:actor,chat,actor:call.owner,id:call.id,kind:'call-ended',until:call.createdAt+60000};
      for(const ws of this.directory.ctx.getWebSockets?.(`alert:${actor}`)??[])try{if(ws.deserializeAttachment?.()?.callAlerts===true)ws.send(JSON.stringify(hint));}catch{}
      const registration=await this.storage.get(`push:${actor}`);
      if(registration?.callAlerts===true&&registration.until>Date.now()&&this.directory.push.secret)this.directory.ctx.waitUntil?.(this.directory.push.send(registration.token,actor,chat,call.owner,pushOptions(registration,{kind:'call-ended',until:hint.until})).catch(()=>{}));
    }
  }
  async notify(call){
    if(call.context.kind==='channel')return;
    for(const actor of call.invited){
      if(actor===call.owner)continue;
      const user=await person(this.storage,actor),pref=await this.storage.get(`media-preferences:${actor}`),registration=await this.storage.get(`push:${actor}`);
      if(!user||user.blocked.includes(call.owner)||pref?.incoming===false||pref?.doNotDisturb)continue;
      const chat=call.context.kind==='direct'?call.owner:call.context.group;
      for(const ws of this.directory.ctx.getWebSockets?.(`alert:${actor}`)??[])try{if(ws.deserializeAttachment?.()?.callAlerts===true)ws.send(JSON.stringify({account:actor,chat,actor:call.owner,id:call.id,kind:'call',until:call.createdAt+60000}));}catch{}
      if(registration?.until<=Date.now()||!registration||!this.directory.push.secret)continue;
      this.directory.ctx.waitUntil?.(this.directory.push.send(registration.token,actor,chat,call.owner,pushOptions(registration,{kind:'call',until:call.createdAt+60000})).catch(()=>{}));
    }
  }
  async nextExpiry(){
    let next=Infinity;
    for(const callId of await this.storage.get('media-active')??[]){const c=await this.storage.get(`media-call:${callId}`);if(c)next=Math.min(next,c.expires,...Object.values(c.joined).map(p=>p.until));}
    for(const prefix of ['media-revoke:','media-close:'])if((await this.storage.list({prefix,limit:1})).size)next=Math.min(next,Date.now()+5000);
    return next;
  }
  async archive(c){
    if(c.archived)return;c.archived=true;
    for(const actor of c.invited){
      if(!await person(this.storage,actor))continue;
      const history=await this.storage.get(`media-recent:${actor}`)??[];
      const row={id:c.id,context:c.context,owner:c.owner,createdAt:c.createdAt,endedAt:Date.now(),missed:actor!==c.owner&&!c.accepted?.includes(actor)&&!c.declined.includes(actor)};
      await this.storage.put(`media-recent:${actor}`,[row,...history.filter(r=>r.id!==c.id)].slice(0,24));
    }
  }
  async enqueue(call,actor,{rejoin=false}={}){
    const row=call.joined[actor];
    call.rejoin??={};
    if(rejoin&&row)call.rejoin[actor]={lease:row.nonce,until:Date.now()+45000};
    else delete call.rejoin[actor];
    if(row){delete call.joined[actor];call.revision++;}
    call.raised=call.raised.filter(id=>id!==actor);
    const job=`media-revoke:${call.id}:${actor}`;
    await this.storage.put(job,{call:call.id,room:call.room,identity:actor});
    this.dirty=true;
    await this.directory.scheduleExpiry(Date.now()+1000);
  }
  async reconcile(filter=null){
    const ids=await this.storage.get('media-active')??[];
    for(const callId of ids){
      const c=await this.storage.get(`media-call:${callId}`);if(!c)continue;
      if(filter?.kind==='channel'&&c.context.server!==filter.id||filter?.kind==='group'&&c.context.group!==filter.id||filter?.kind==='account'&&!c.invited.includes(filter.id)&&!c.joined[filter.id])continue;
      let changed=false;
      for(const actor of Object.keys(c.joined)){
        let valid=false,rejoin=false;
        try{const a=await mediaAuthority(this.storage,c,actor),alive=!c.ended&&c.expires>Date.now()&&c.joined[actor].until>Date.now();valid=alive&&grantSignature(c,actor,a)===c.joined[actor].grant;rejoin=alive&&!valid&&!c.moderation?.[actor]?.disconnected;}catch{}
        if(!valid){await this.enqueue(c,actor,{rejoin});changed=true;}
      }
      if(c.context.kind==='direct'){
        try{await mediaAuthority(this.storage,c,c.owner);}catch{c.ended=true;changed=true;}
      }
      if(!Object.keys(c.joined).length&&(Date.now()-c.createdAt>60000||c.ended)){
        c.ended=true;
        await this.archive(c);
        await this.storage.put(`media-close:${c.id}`,{call:c.id,room:c.room});
        this.dirty=true;
        await this.storage.put('media-active',(await this.storage.get('media-active')??[]).filter(id=>id!==c.id));
        await this.directory.scheduleExpiry(Date.now()+1000);changed=true;
      }
      if(changed)await this.save(c);
    }
  }
  async drain(){
    if(this.running)return this.running;
    return this.running=this._drain().finally(()=>this.running=null);
  }
  async _drain(){
    if(!this.provider.configured)return;
    // SFU HTTP is outside the Directory input gate: calls cannot stall texts.
    // Four jobs, two at a time, cap network work at two 8-second RPC windows.
    // A cursor and retry backoff stop an unavailable room starving other jobs.
    const pending=[];
    for(const prefix of ['media-revoke:','media-close:']){
      await reenter(this.directory.ctx,async()=>{
        const cursor=await this.storage.get(`media-drain-cursor:${prefix}`);
        let jobs=await this.storage.list({prefix,...(cursor?{start:cursor+'\0'}:{}),limit:8});
        if(!jobs.size&&cursor)jobs=await this.storage.list({prefix,limit:8});
        if(jobs.size)await this.storage.put(`media-drain-cursor:${prefix}`,[...jobs.keys()].at(-1));
        else await this.storage.delete(`media-drain-cursor:${prefix}`);
        pending.push(...[...jobs].filter(([,job])=>(job.retryAt??0)<=Date.now()).slice(0,2).map(([key,job])=>({prefix,key,job})));
      });
    }
    let next=0;
    const work=async()=>{
      while(next<pending.length){
        const {prefix,key,job}=pending[next++];
        try{
          if(prefix==='media-revoke:')await this.provider.remove(job.room,job.identity);else await this.provider.close(job.room);
          await reenter(this.directory.ctx,async()=>{
            const latest=await this.storage.get(key);
            if(JSON.stringify(latest)!==JSON.stringify(job))return;
            await this.storage.delete(key);
            if(job.identity)await this.storage.put(`media-cutoff:${job.call}:${job.identity}`,seconds()+1);
            if(prefix==='media-close:'){
              const c=await this.storage.get(`media-call:${job.call}`);
              if(c?.ended){
                if(await this.storage.get(`media-scope:${c.scope}`)===c.id)await this.storage.delete(`media-scope:${c.scope}`);
                await this.storage.delete(`media-call:${job.call}`);
                for(const [cutoff]of await this.storage.list({prefix:`media-cutoff:${job.call}:`,limit:64}))await this.storage.delete(cutoff);
              }
            }
          });
        }catch(error){
          await this.issue(error,prefix==='media-revoke:'?'revoke':'close');
          await reenter(this.directory.ctx,async()=>{
            if(JSON.stringify(await this.storage.get(key))!==JSON.stringify(job))return;
            const attempts=Math.min(6,(job.attempts??0)+1);
            await this.storage.put(key,{...job,attempts,retryAt:Date.now()+Math.min(60000,5000*2**(attempts-1))});
          });
        }
      }
    };
    await Promise.all([work(),work()]);
    this.dirty=(await this.storage.list({prefix:'media-revoke:',limit:1})).size>0||(await this.storage.list({prefix:'media-close:',limit:1})).size>0;
    if(this.dirty)await this.directory.scheduleExpiry(Date.now()+5000);
  }
  async issue(error,operation){
    await this.storage.put('media-last-issue',{operation,at:Date.now(),status:Number.isInteger(error.providerStatus)?error.providerStatus:0,code:error.providerCode??'transport'});
  }
  async removeAccount(actor){
    for(const callId of await this.storage.get('media-active')??[]){
      const c=await this.storage.get(`media-call:${callId}`);if(!c)continue;
      if(c.joined[actor])await this.enqueue(c,actor);
      if(c.owner===actor&&c.context.kind==='direct')c.ended=true;
      if(!c.declined.includes(actor)&&c.invited.includes(actor))c.declined.push(actor);
      await this.save(c);
    }
    await this.reconcile();
  }
  async request(user,data){
    const actor=user.id,now=Date.now();
    if(data.op==='status'){fields(data,[]);return {configured:this.provider.configured,security:'transport-encrypted',transportRevision:6,features:['stage-v1','grant-refresh-v1','call-expressions-v1'],lastIssue:await this.storage.get('media-last-issue')??null};}
    if(data.op==='preferences'){
      fields(data,['incoming','doNotDisturb']);if(typeof data.incoming!=='boolean'||typeof data.doNotDisturb!=='boolean')throw fail('Invalid call preferences');
      await this.storage.put(`media-preferences:${actor}`,{incoming:data.incoming,doNotDisturb:data.doNotDisturb});return {ok:true};
    }
    if(data.op==='sync'){
      fields(data,[]);await this.reconcile();
      const calls=[];
      for(const callId of await this.storage.get('media-active')??[]){const c=await this.storage.get(`media-call:${callId}`);if(!c)continue;try{const a=await mediaAuthority(this.storage,c,actor);c.stage=a.stage;if(c.context.kind!=='channel'||c.joined[actor]||(c.rejoin?.[actor]?.until??0)>now)calls.push(project(c,actor));}catch{}}
      const pref=await this.storage.get(`media-preferences:${actor}`);
      if(pref?.doNotDisturb||pref?.incoming===false)for(const c of calls)c.incoming=false;
      return {configured:this.provider.configured,calls,recent:await this.storage.get(`media-recent:${actor}`)??[]};
    }
    if(!this.provider.configured)throw fail('Live calls are not configured yet',503);
    if(data.op==='start'||data.op==='inspect'){
      fields(data,['context']);const destination=context(data.context);
      const invited=destination.kind==='direct'?[actor,destination.peer]:[actor];
      if(invited[0]===invited[1])throw fail('Choose another person');
      const probe={context:destination,invited,joined:{}};
      const authority=await mediaAuthority(this.storage,probe,actor);
      if(authority.members.length>64)throw fail('This group exceeds the current call-host participant capacity',429);
      const scope=destination.kind==='direct'?`direct:${[...invited].sort().join(':')}`:destination.kind==='group'?`group:${destination.group}`:`channel:${destination.server}:${destination.channel}`;
      let activeId=await this.storage.get(`media-scope:${scope}`);
      if(!activeId&&destination.kind==='channel'){
        const previousId=await this.storage.get(`media-scope:channel:${destination.channel}`),previous=previousId?await this.storage.get(`media-call:${previousId}`):null;
        if(previous?.context.server===destination.server&&previous.context.channel===destination.channel)activeId=previousId;
      }
      const active=activeId?await this.storage.get(`media-call:${activeId}`):null;
      if(active&&!active.ended&&active.expires>now)return {call:project(active,actor),securityPending:(await this.storage.list({prefix:`media-revoke:${active.id}:`,limit:1})).size>0};
      if(data.op==='inspect')return {call:null};
      const activeCalls=await this.storage.get('media-active')??[];if(activeCalls.length>=32)throw fail('The free call host is at capacity',429);
      const rate=await this.storage.get(`media-rate:${actor}`)??0;if(now-rate<10000)throw fail('Wait before starting another call',429);
      if(destination.kind==='direct'){
        const pref=await this.storage.get(`media-preferences:${destination.peer}`)??{incoming:true};
        if(!pref.incoming||pref.doNotDisturb)throw fail('This friend is not accepting calls right now',403);
      }
      const c={id:key(),room:`lc_${key()}`,scope,context:destination,stage:authority.stage,owner:actor,invited:authority.members,joined:{},accepted:[],declined:[],moderation:{},speakers:[],raised:[],revision:1,createdAt:now,expires:now+60000};
      await this.storage.put({[`media-call:${c.id}`]:c,[`media-scope:${scope}`]:c.id,'media-active':[...activeCalls,c.id],[`media-rate:${actor}`]:now});
      await this.directory.scheduleExpiry(now+60000);wake(this.directory,c.invited);await this.notify(c);return {call:project(c,actor)};
    }
    if(!short.test(data.call??''))throw fail('Invalid call');
    const c=await this.read(data.call),authority=await mediaAuthority(this.storage,c,actor);
    c.stage=authority.stage;
    if(data.op==='join'){
      fields(data,['call']);
      if(c.moderation?.[actor]?.disconnected)throw fail('A moderator disconnected you from this call',403);
      if(c.context.kind==='channel'){
        const server=await this.storage.get(`community:${c.context.server}`),limit=server?.channels[c.context.channel]?.userLimit??0;
        if(limit>0&&!(c.joined[actor]?.until>now)&&Object.values(c.joined).filter(row=>row.until>now).length>=limit)throw fail('Oh no! The voice channel is full... I mean you could ask your friends.',423);
      }
      if(Object.keys(c.joined).length>=64&&!c.joined[actor])throw fail('This call is full',429);
      if(await this.storage.get(`media-revoke:${c.id}:${actor}`))return {outsideGate:async()=>{
        await this.drain();
        const next=await reenter(this.directory.ctx,async()=>{
          if(await this.storage.get(`media-revoke:${c.id}:${actor}`))throw fail('Previous call access is still being revoked. Try again.',503);
          return this.request(user,data);
        });
        return next.outsideGate?next.outsideGate():Response.json(next,{headers:{'Cache-Control':'no-store'}});
      }};
      const cutoff=await this.storage.get(`media-cutoff:${c.id}:${actor}`)??0;
      if(seconds()-1<=cutoff)throw fail('Call access is refreshing. Try again in a few seconds.',409);
      const nonce=key(),grant=grantFor(c,actor,authority);
      if(c.context.kind!=='direct'){
        c.invited=authority.members;
        c.accepted=c.accepted.filter(id=>c.invited.includes(id));c.declined=c.declined.filter(id=>c.invited.includes(id));
        c.speakers=c.speakers.filter(id=>c.invited.includes(id));c.raised=c.raised.filter(id=>c.invited.includes(id));
        c.moderation=Object.fromEntries(Object.entries(c.moderation).filter(([id])=>c.invited.includes(id)));
      }
      if(!c.accepted.includes(actor))c.accepted.push(actor);
      c.joined[actor]={nonce,until:now+45000,grant:grantSignature(c,actor,authority),...(authority.stage?{stageRole:authority.permissions.has('speak')?'speaker':'audience'}:{})};delete (c.rejoin??{})[actor];c.declined=c.declined.filter(id=>id!==actor);c.revision++;c.expires=now+60000;await this.save(c);
      await this.directory.scheduleExpiry(now+45000);
      await this.stopRinging(c,[actor]);
      return {outsideGate:async()=>{
        // All pending revocations complete before any new media grant.
        await this.drain();
        if((await this.storage.list({prefix:`media-revoke:${c.id}:`,limit:1})).size)throw fail('Call security changes are still pending',503);
        try{await this.provider.create(c.room);}catch(error){await this.issue(error,'create');throw error;}
        return reenter(this.directory.ctx,async()=>{
          const latest=await this.read(c.id),a=await mediaAuthority(this.storage,latest,actor);
          if((await this.storage.list({prefix:`media-revoke:${latest.id}:`,limit:1})).size)throw fail('Call security changes are still pending',503);
          if(latest.joined[actor]?.nonce!==nonce||latest.joined[actor].until<=Date.now()||grantSignature(latest,actor,a)!==latest.joined[actor].grant)throw fail('Call permissions changed. Join again.',409);
          const capabilities=dataCapabilities(latest,actor,a);
          return Response.json({call:project(latest,actor),url:this.provider.url,token:this.provider.token(actor,grant,{metadata:JSON.stringify(capabilities)}),dataCapabilities:capabilities,publishSources:grant.canPublishSources,lease:nonce,leaseUntil:latest.joined[actor].until,leaseDurationMs:Math.max(0,latest.joined[actor].until-Date.now())},{headers:{'Cache-Control':'no-store'}});
        });
      }};
    }
    if(data.op==='heartbeat'){
      fields(data,['call','lease']);const row=c.joined[actor];
      if(!row&&c.rejoin?.[actor]?.lease===data.lease&&c.rejoin[actor].until>now&&!c.moderation?.[actor]?.disconnected)throw fail('Call permissions changed. Refresh your call authorization.',409);
      if(!row||row.nonce!==data.lease||row.until<=now||row.grant!==grantSignature(c,actor,authority))throw fail('Call access changed. Disconnect and rejoin.',403);
      row.until=now+45000;c.expires=now+60000;await this.storage.put(`media-call:${c.id}`,c);await this.directory.scheduleExpiry(now+45000);return {call:project(c,actor),leaseUntil:row.until,leaseDurationMs:Math.max(0,row.until-Date.now())};
    }
    if(data.op==='leave'||data.op==='decline'||data.op==='end'){
      fields(data,data.op==='leave'?['call','lease']:['call']);
      if(data.op==='leave'&&((data.lease!=null&&c.joined[actor]?.nonce!==data.lease)||(c.joined[actor]&&data.lease==null)))return {ok:true};
      if(data.op==='end'&&c.context.kind!=='direct'&&!(c.context.kind==='channel'?authority.permissions.has('manageChannel'):authority.moderator))throw fail('Only a conversation administrator can end this call for everyone',403);
      if(data.op==='decline'&&!c.declined.includes(actor))c.declined.push(actor);
      if(data.op==='decline')await this.stopRinging(c,[actor]);
      if(c.joined[actor])await this.enqueue(c,actor);
      if(data.op==='end'||c.context.kind==='direct'){
        c.ended=true;for(const identity of Object.keys(c.joined))await this.enqueue(c,identity);
      }
      c.revision++;await this.save(c);await this.reconcile();return {ok:true};
    }
    if(data.op==='moderate'){
      fields(data,['call','member','action','enabled']);
      if(!authority.moderator||!id.test(data.member??'')||!authority.members.includes(data.member)||data.member===actor)throw fail('You cannot moderate this participant',403);
      if(!['mute','deafen','disconnect','speaker'].includes(data.action)||typeof data.enabled!=='boolean')throw fail('Invalid moderation action');
      if(c.context.kind==='channel'){
        const s=await this.storage.get(`community:${c.context.server}`),permission=data.action==='disconnect'?'move':data.action==='speaker'?'manageChannel':'mute';
        if(!mayModerateCommunity(s,actor,data.member,permission,s.channels[c.context.channel]))throw fail('Your role cannot moderate this participant',403);
      }else if(c.context.kind==='group'){
        const g=await this.storage.get(`group:${c.context.group}`);
        if(data.member===g.owner||g.admins.includes(data.member)&&actor!==g.owner)throw fail('Your role cannot moderate this participant',403);
      }
      if(data.action==='speaker'){
        if(!authority.stage)throw fail('Speaker controls require a stage');
        c.raised=c.raised.filter(v=>v!==data.member);
        c.speakers=c.speakers.filter(v=>v!==data.member);if(data.enabled)c.speakers.push(data.member);
      }else{
        c.moderation[data.member]??={};c.moderation[data.member][{mute:'muted',deafen:'deafened',disconnect:'disconnected'}[data.action]]=data.enabled;
      }
      if(c.joined[data.member])await this.enqueue(c,data.member,{rejoin:data.action!=='disconnect'});c.revision++;await this.save(c);return {call:project(c,actor)};
    }
    if(data.op==='raise-hand'){
      fields(data,['call','enabled']);if(typeof data.enabled!=='boolean'||!authority.stage)throw fail('Invalid stage action');
      if(!c.joined[actor]||c.joined[actor].until<=now)throw fail('Join the stage before raising your hand',403);
      if(data.enabled&&authority.permissions.has('speak'))throw fail('Speakers already have microphone access',409);
      c.raised=c.raised.filter(v=>v!==actor);if(data.enabled)c.raised.push(actor);c.revision++;await this.save(c);return {call:project(c,actor)};
    }
    throw fail('Unknown call action');
  }
}
