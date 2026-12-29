import {memberContactAllowed} from './member_contacts.mjs';
import {createHash} from 'node:crypto';
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const chunk=32768,maxBytes=16*1024*1024,capacity=128*1024*1024;
const pairKey=(owner,recipient)=>`${owner}:${recipient}`;
const response=value=>Response.json(value,{headers:{'Cache-Control':'no-store'}});
async function discard(storage,pair,head){
  if(!head)return;
  for(let i=0;i<head.next;i++)await storage.delete(`profile-part:${pair}:${head.id}:${i}`);
  await storage.put('profile-bytes',Math.max(0,(await storage.get('profile-bytes')??0)-head.bytes));
}
export async function clearProfiles(storage,id){
  for(const pair of await storage.get(`profile-index:${id}`)??[]){
    await discard(storage,pair,await storage.get(`profile-current:${pair}`));
    await discard(storage,pair,await storage.get(`profile-pending:${pair}`));
    await storage.delete(`profile-current:${pair}`);await storage.delete(`profile-pending:${pair}`);
    const peer=pair.split(':').find(v=>v!==id);
    if(peer)await storage.put(`profile-index:${peer}`,(await storage.get(`profile-index:${peer}`)??[]).filter(v=>v!==pair));
  }
  await storage.delete(`profile-index:${id}`);
}
export async function profileRequest(service,user,data,action){
  const storage=service.ctx.storage,actor=user.id;
  if(!/^[a-f0-9]{64}$/.test(data.peer??''))throw fail('Invalid profile recipient');
  const peerName=await storage.get(`identity:${data.peer}`),peer=peerName?await storage.get(`user:${peerName}`):null;
  if(!peer||user.blocked.includes(peer.id)||peer.blocked.includes(actor))throw fail('Profile unavailable',404);
  let approved=await memberContactAllowed(storage,actor,peer.id);
  for(const requestId of user.requests){const row=await storage.get(`request:${requestId}`);if(row?.status==='accepted'&&((row.from===actor&&row.to===peer.id)||(row.to===actor&&row.from===peer.id))){approved=true;break;}}
  if(!approved)throw fail('Profiles require approved friendship',403);
  const pair=action==='profile-get'?pairKey(peer.id,actor):pairKey(actor,peer.id);
  const current=await storage.get(`profile-current:${pair}`),pending=await storage.get(`profile-pending:${pair}`);
  if(action==='profile-get'){
    if(!current)throw fail('No shared profile yet',404);
    if(data.index===undefined)return response(current);
    if(data.id!==current.id||!Number.isInteger(data.index)||data.index<0||data.index>=current.next)throw fail('Profile changed; retry',409);
    return response({data:await storage.get(`profile-part:${pair}:${current.id}:${data.index}`)});
  }
  if(action==='profile-open'){
    if(!/^[A-Za-z0-9_-]{24}$/.test(data.id??'')||!Number.isSafeInteger(data.version)||data.version<1||!Number.isSafeInteger(data.bytes)||data.bytes<1||data.bytes>maxBytes||!/^[a-f0-9]{64}$/.test(data.hash??''))throw fail('Invalid encrypted profile');
    for(const head of [current,pending])if(head?.id===data.id){if(head.hash!==data.hash||head.version!==data.version||head.bytes!==data.bytes)throw fail('Profile identifier occupied',409);return response({next:head.next,complete:head===current});}
    if(data.version<=Math.max(current?.version??0,pending?.version??0))throw fail('Profile version changed; retry with a newer version',409);
    const used=(await storage.get('profile-bytes')??0)-(pending?.bytes??0);
    if(used+data.bytes>capacity)throw fail('Free profile storage is full',507);
    const ownerIndex=await storage.get(`profile-index:${actor}`)??[],recipientIndex=await storage.get(`profile-index:${peer.id}`)??[];
    if((!ownerIndex.includes(pair)&&ownerIndex.length>=500)||(!recipientIndex.includes(pair)&&recipientIndex.length>=500))throw fail('Profile sharing capacity reached',429);
    await storage.transaction(async tx=>{
      await discard(tx,pair,pending);
      await tx.put('profile-bytes',used+data.bytes);
      await tx.put(`profile-pending:${pair}`,{id:data.id,version:data.version,bytes:data.bytes,hash:data.hash,next:0});
      if(!ownerIndex.includes(pair))await tx.put(`profile-index:${actor}`,[...ownerIndex,pair]);
      if(!recipientIndex.includes(pair))await tx.put(`profile-index:${peer.id}`,[...recipientIndex,pair]);
    });
    return response({next:0,complete:false});
  }
  if(!pending||data.id!==pending.id)throw fail('Profile upload not found',404);
  if(action==='profile-put'){
    const length=Math.min(chunk,pending.bytes-data.index*chunk);
    if(!Number.isInteger(data.index)||data.index<0||data.index>pending.next||data.index>=Math.ceil(pending.bytes/chunk)||typeof data.data!=='string'||data.data.length!==length||!/^[A-Za-z0-9_.-]+$/.test(data.data))throw fail('Invalid profile chunk');
    const key=`profile-part:${pair}:${pending.id}:${data.index}`;
    if(data.index<pending.next){if(await storage.get(key)!==data.data)throw fail('Profile chunk changed',409);return response({next:pending.next});}
    pending.next++;
    await storage.transaction(async tx=>{await tx.put(key,data.data);await tx.put(`profile-pending:${pair}`,pending);});
    return response({next:pending.next});
  }
  if(action==='profile-commit'){
    if(pending.next!==Math.ceil(pending.bytes/chunk))throw fail('Profile upload incomplete',409);
    const hash=createHash('sha256');
    for(let i=0;i<pending.next;i++)hash.update(await storage.get(`profile-part:${pair}:${pending.id}:${i}`));
    if(hash.digest('hex')!==pending.hash)throw fail('Profile integrity mismatch',409);
    await storage.transaction(async tx=>{await discard(tx,pair,current);await tx.put(`profile-current:${pair}`,pending);await tx.delete(`profile-pending:${pair}`);});
    return response({ok:true});
  }
  throw fail('Invalid profile operation');
}
