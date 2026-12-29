import {randomBytes,createHash,timingSafeEqual} from 'node:crypto';

const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const id=()=>randomBytes(18).toString('base64url');
const identifier=/^[A-Za-z0-9_-]{24}$/;
const hash=value=>createHash('sha256').update(value).digest('hex');
const defaults={burst:12,window:5,mentions:10,links:8,duplicates:false};
function fields(data,keys){if(Object.keys(data).some(k=>!['op','server','revision',...keys].includes(k)))throw fail('Unknown safety field');}
function text(value,max){if(typeof value!=='string'||!value.trim()||value.length>max||/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(value))throw fail('Invalid safety text');return value.trim();}
function manager(s,actor,permissions){if(!permissions(s,actor).has('manageServer'))throw fail('Server management permission required',403);}
function viewer(s,actor,channel,permissions){const c=s.channels[channel],p=c?permissions(s,actor,c):new Set();if(!p.has('view')||!p.has('history'))throw fail('Channel unavailable',403);return c;}
function reviewer(s,actor,channel,permissions){const c=viewer(s,actor,channel,permissions);if(!permissions(s,actor,c).has('manageMessage'))throw fail('Message moderation permission required',403);}
function audit(s,actor,action,target){s.audit??=[];s.audit.push({id:id(),actor,action,target,at:Date.now()});if(s.audit.length>200)s.audit.shift();}
function checkRevision(s,data){if(s.revision!==data.revision)throw fail('Server changed; refresh and retry',409);}
export function projectSafety(result,server,actor,permissions){
  delete result.integrations;
  // Keep the legacy flag false so older apps also allow intentional repeats.
  result.safety={...defaults,...server.safety,duplicates:false};
  result.commands=Object.entries(server.integrations??{}).flatMap(([member,bot])=>
    bot.revoked||bot.expires<=Date.now()?[]:bot.channels.filter(channel=>
      server.channels[channel]&&permissions(server,actor,server.channels[channel]).has('history')&&
      permissions(server,member,server.channels[channel]).has('history')).flatMap(channel=>
        bot.commands.map(command=>({member,name:bot.name,channel,command}))));
  // Public bot labels contain no token hash or private channel grants.
  for(const [member,row]of Object.entries(result.members))if(server.integrations?.[member])row.bot=true;
}
export function restrictIntegration(server,actor,channel,result,now){
  const integration=server.integrations?.[actor];
  if(!integration)return result;
  if(integration.revoked||integration.expires<=now)return new Set();
  const allowed=new Set(integration.scopes);
  if(channel&&!integration.channels.includes(channel.id))return new Set();
  return new Set([...result].filter(p=>allowed.has(p)));
}

export async function enforceBurst(tx,s,actor,channel,now){
  if(actor===s.owner)return;
  const rule={...defaults,...s.safety},key=`community-burst:${s.id}:${channel}:${actor}`;
  const state=await tx.get(key)??{since:now,count:0};
  if(now-state.since>=rule.window*1000){state.since=now;state.count=0;}
  if(state.count>=rule.burst)throw fail('Messages are arriving too quickly. Try again in a moment.',429);
  state.count++;await tx.put(key,state);
}

// Integration events contain metadata and references only. Bots fetch/decrypt
// messages with their own registered identity, exactly like another member.
export async function integrationEvent(tx,s,row){
  for(const [actor,bot]of Object.entries(s.integrations??{})){
    if(bot.revoked||bot.expires<=Date.now()||!bot.channels.includes(row.channel)||!row.recipients.includes(actor))continue;
    const command=row.command?.member===actor&&bot.events.includes('command');
    if(!command&&!bot.events.includes('message'))continue;
    const key=`community-bot-events:${s.id}:${actor}`,state=await tx.get(key)??{next:1,rows:[]};
    state.rows.push({cursor:state.next++,type:command?'command':'message',...(command?{command:row.command.name}:{}),channel:row.channel,message:row.id,actor:row.from,at:row.receivedAt});
    state.rows=state.rows.slice(-128);await tx.put(key,state);
  }
}
export function validateCommand(s,channel,command,permissions){
  if(command===undefined)return;
  const bot=s.integrations?.[command?.member];
  if(!command||Object.keys(command).length!==2||typeof command.name!=='string'||!bot||bot.revoked||bot.expires<=Date.now()||
    !bot.events.includes('command')||!bot.commands.includes(command.name)||!bot.channels.includes(channel.id)||
    !permissions(s,command.member,channel).has('history'))throw fail('Slash command unavailable',403);
}

export async function serverSafetyRequest(directory,actor,data,permissions,dispatch){
  const storage=directory.ctx.storage,now=Date.now();
  let revokedMember=null;
  const s=await storage.get(`community:${data.server}`);
  if(!s||s.deleted||!s.members[actor])throw fail('Server unavailable',403);
  if(data.op==='safety-get'){
    fields(data,[]);manager(s,actor,permissions);return {rules:{...defaults,...s.safety,duplicates:false}};
  }
  if(data.op==='safety-set'){
    fields(data,['rules']);manager(s,actor,permissions);checkRevision(s,data);
    const r=data.rules;
    if(!r||Object.keys(r).length!==5||Object.keys(defaults).some(k=>!Object.hasOwn(r,k))||
      !Number.isInteger(r.burst)||r.burst<3||r.burst>60||!Number.isInteger(r.window)||r.window<1||r.window>60||
      !Number.isInteger(r.mentions)||r.mentions<1||r.mentions>50||!Number.isInteger(r.links)||r.links<0||r.links>30||typeof r.duplicates!=='boolean')throw fail('Invalid safety rules');
    s.safety={...r,duplicates:false};audit(s,actor,'safety-set',null);
  } else if(data.op==='report-create'){
    fields(data,['channel','message','reason','evidence']);viewer(s,actor,data.channel,permissions);
    if(!identifier.test(data.message??''))throw fail('Invalid reported message');
    const target=await storage.get(`community-message:${data.channel}:${data.message}`);
    if(!target||target.server!==s.id||!target.recipients.includes(actor))throw fail('Message unavailable',404);
    const reason=text(data.reason,500),evidence=data.evidence===undefined?null:text(data.evidence,2000);
    const key=`community-reports:${s.id}`,rows=await storage.get(key)??[];
    if(rows.some(r=>r.reporter===actor&&r.message===target.id&&r.state==='open'))throw fail('This message is already reported',409);
    if(rows.length>=128)throw fail('Report inbox is full; ask a moderator to resolve older reports',507);
    const report={id:id(),reporter:actor,author:target.from,channel:data.channel,message:target.id,reason,evidence,state:'open',at:now};
    rows.push(report);await storage.put(key,rows);return {ok:true};
  } else if(data.op==='report-list'){
    fields(data,[]);
    const rows=await storage.get(`community-reports:${s.id}`)??[];
    return {reports:rows.filter(r=>{try{reviewer(s,actor,r.channel,permissions);return true;}catch{return false;}})};
  } else if(data.op==='report-resolve'){
    fields(data,['report']);const key=`community-reports:${s.id}`,rows=await storage.get(key)??[];
    const row=rows.find(r=>r.id===data.report);if(!row)throw fail('Report unavailable',404);
    reviewer(s,actor,row.channel,permissions);
    await storage.put(key,rows.filter(r=>r.id!==row.id));audit(s,actor,'report-resolve',row.message);
  } else if(data.op==='integration-list'){
    fields(data,[]);manager(s,actor,permissions);
    return {integrations:Object.entries(s.integrations??{}).map(([member,row])=>{const safe={...row,member};delete safe.tokenHash;return safe;})};
  } else if(data.op==='integration-install'){
    fields(data,['member','name','channels','scopes','events','commands','expiresIn']);
    if(s.owner!==actor)throw fail('Only the owner may install a bot',403);checkRevision(s,data);
    if(!s.members[data.member]||data.member===s.owner)throw fail('Choose an existing member with a separate bot identity');
    s.integrations??={};if(!s.integrations[data.member]&&Object.keys(s.integrations).length>=8)throw fail('Integration capacity reached',507);
    const name=text(data.name,48),scopes=data.scopes,channels=data.channels,events=data.events,commands=data.commands;
    if(!Array.isArray(channels)||!channels.length||channels.length>16||new Set(channels).size!==channels.length||channels.some(c=>!s.channels[c]||!permissions(s,actor,s.channels[c]).has('view'))||
      !Array.isArray(scopes)||new Set(scopes).size!==scopes.length||scopes.some(p=>!['view','history','send','react','upload'].includes(p))||!scopes.includes('view')||!scopes.includes('history')||
      !Array.isArray(events)||events.length>2||events.some(v=>!['message','command'].includes(v))||
      !Array.isArray(commands)||commands.length>16||new Set(commands).size!==commands.length||commands.some(v=>typeof v!=='string'||! /^[a-z][a-z0-9_-]{0,23}$/.test(v))||
      !Number.isInteger(data.expiresIn)||data.expiresIn<3600||data.expiresIn>2592000)throw fail('Invalid integration grants');
    const token=randomBytes(32).toString('base64url');
    s.integrations[data.member]={name,installedBy:actor,installedAt:now,channels,scopes,events,commands,expires:now+data.expiresIn*1000,revoked:false,tokenHash:hash(token)};
    audit(s,actor,'integration-install',data.member);s.revision++;
    await storage.put(`community:${s.id}`,s);
    return {changed:true,token};
  } else if(data.op==='integration-revoke'){
    fields(data,['member']);if(s.owner!==actor)throw fail('Only the owner may revoke a bot',403);checkRevision(s,data);
    const bot=s.integrations?.[data.member];if(!bot)throw fail('Integration unavailable',404);
    bot.revoked=true;delete bot.tokenHash;
    revokedMember=data.member;delete s.members[revokedMember];
    for(const channel of Object.values(s.channels)){
      delete channel.overrides[revokedMember];
      if(channel.members)channel.members=channel.members.filter(id=>id!==revokedMember);
    }
    for(const event of Object.values(s.events??{})){
      event.interested=event.interested.filter(id=>id!==revokedMember);
      if(event.host===revokedMember)event.host=s.owner;
    }
    audit(s,actor,'integration-revoke',data.member);
  } else if(data.op==='integration-events'||data.op==='integration-webhook'){
    fields(data,data.op==='integration-events'?['token','after']:['token','event']);
    const bot=s.integrations?.[actor],expected=bot?.tokenHash;
    if(!bot||bot.revoked||bot.expires<=now||typeof data.token!=='string'||data.token.length!==43||!expected||
      !timingSafeEqual(Buffer.from(expected,'hex'),Buffer.from(hash(data.token),'hex')))throw fail('Integration access revoked or expired',403);
    const rateKey=`community-bot-rate:${s.id}:${actor}`,rate=await storage.get(rateKey)??{at:now,count:0};
    if(now-rate.at>=10000){rate.at=now;rate.count=0;}if(++rate.count>20)throw fail('Integration request rate exceeded',429);await storage.put(rateKey,rate);
    if(data.op==='integration-webhook'){
      const e=data.event;if(!e||e.op!=='send'||e.server!==s.id||!bot.channels.includes(e.channel))throw fail('Webhook must contain an encrypted message for an authorized channel',403);
      return dispatch({...e});
    }
    if(!Number.isSafeInteger(data.after)||data.after<0)throw fail('Invalid event cursor');
    const state=await storage.get(`community-bot-events:${s.id}:${actor}`)??{next:1,rows:[]};
    const rows=state.rows.filter(r=>r.cursor>data.after&&bot.channels.includes(r.channel)&&s.channels[r.channel]&&permissions(s,actor,s.channels[r.channel]).has('history'));
    return {events:rows.slice(0,32),cursor:rows.length?rows[Math.min(31,rows.length-1)].cursor:data.after,
      more:rows.length>32,gap:data.after>0&&state.rows.length>0&&data.after<state.rows[0].cursor-1};
  } else if(data.op==='command-run'){
    fields(data,['member','channel','message','command']);viewer(s,actor,data.channel,permissions);
    const bot=s.integrations?.[data.member];
    if(!bot||bot.revoked||bot.expires<=now||!bot.events.includes('command')||!bot.commands.includes(data.command)||!bot.channels.includes(data.channel)||
      !permissions(s,data.member,s.channels[data.channel]).has('history'))throw fail('Command unavailable',403);
    const target=await storage.get(`community-message:${data.channel}:${data.message}`);
    if(!target||target.server!==s.id||target.from!==actor||!target.recipients.includes(data.member))throw fail('Send the encrypted command in this channel first',403);
    const key=`community-bot-events:${s.id}:${data.member}`,state=await storage.get(key)??{next:1,rows:[]};
    if(state.rows.some(r=>r.type==='command'&&r.message===target.id))return {ok:true};
    state.rows.push({cursor:state.next++,type:'command',command:data.command,channel:data.channel,message:target.id,actor,at:now});state.rows=state.rows.slice(-128);
    await storage.put(key,state);return {ok:true};
  } else throw fail('Unknown safety operation');
  s.revision++;
  await storage.transaction(async tx=>{
    await tx.put(`community:${s.id}`,s);
    if(revokedMember){
      await tx.delete(`community-bot-events:${s.id}:${revokedMember}`);
      const index=`community-user:${revokedMember}`;
      await tx.put(index,(await tx.get(index)??[]).filter(id=>id!==s.id));
    }
  });
  return {changed:true};
}
