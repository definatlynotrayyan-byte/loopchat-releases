import {memberContactAllowed} from './member_contacts.mjs';
// Banner originals are encrypted by the client and uploaded in bounded chunks.
// Decryption keys exist only in the owner's vault and encrypted friend profiles.
const MAX=20*1024*1024, CHUNK=65536, CAPACITY=256*1024*1024;
const token=/^[A-Za-z0-9_-]{24}$/, identity=/^[a-f0-9]{64}$/;
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const key=(owner,id,index)=>`banner-part:${owner}:${id}:${index}`;
async function discard(storage,owner,head){
  if(!head)return;
  for(let i=0;i<head.next;i+=128)await storage.delete(Array.from({length:Math.min(128,head.next-i)},(_,offset)=>key(owner,head.id,i+offset)));
  await storage.put('banner-bytes',Math.max(0,(await storage.get('banner-bytes')??0)-head.bytes-16*Math.ceil(head.bytes/CHUNK)));
}
export async function clearBanners(storage,owner){
  const state=await storage.get(`banners:${owner}`);
  if(!state)return;
  await discard(storage,owner,state.current);await discard(storage,owner,state.pending);await discard(storage,owner,state.previous);
  await storage.delete(`banners:${owner}`);
}
export async function bannerRequest(directory,user,data,action){
  const storage=directory.ctx.storage,owner=action==='banner-get'?data.owner:user.id;
  if(!identity.test(owner??''))throw fail('Invalid banner owner');
  if(action==='banner-get' && owner!==user.id){
    const name=await storage.get(`identity:${owner}`),peer=name?await storage.get(`user:${name}`):null;
    if(!peer||user.blocked.includes(owner)||peer.blocked.includes(user.id))throw fail('Banner unavailable',404);
    let accepted=await memberContactAllowed(storage,user.id,owner);
    for(const id of user.requests){const r=await storage.get(`request:${id}`);if(r?.status==='accepted'&&((r.from===owner&&r.to===user.id)||(r.from===user.id&&r.to===owner))){accepted=true;break;}}
    if(!accepted)throw fail('Banner requires approved friendship',403);
  }
  if(!token.test(data.id??''))throw fail('Invalid banner identifier');
  const state=await storage.get(`banners:${owner}`)??{current:null,pending:null,previous:null};
  if(action==='banner-open'){
    if(!Number.isSafeInteger(data.bytes)||data.bytes<1||data.bytes>MAX)throw fail('Choose a banner up to 20 MiB',413);
    for(const head of [state.current,state.pending])if(head?.id===data.id){if(head.bytes!==data.bytes)throw fail('Banner identifier occupied',409);return {next:head.next,complete:head.complete};}
    const reserved=data.bytes+16*Math.ceil(data.bytes/CHUNK),prior=state.pending;
    const used=(await storage.get('banner-bytes')??0)-(prior?prior.bytes+16*Math.ceil(prior.bytes/CHUNK):0);
    if(used+reserved>CAPACITY)throw fail('Free banner storage is full',507);
    await storage.transaction(async tx=>{
      await discard(tx,owner,prior);await tx.put('banner-bytes',used+reserved);
      state.pending={id:data.id,bytes:data.bytes,next:0,complete:false};await tx.put(`banners:${owner}`,state);
    });
    return {next:0,complete:false};
  }
  const head=state.current?.id===data.id?state.current:state.pending?.id===data.id?state.pending:state.previous?.id===data.id?state.previous:null;
  if(!head)throw fail('Banner unavailable',404);
  if(action==='banner-get'){
    if(!head.complete || (owner!==user.id && head===state.pending))throw fail('Banner unavailable',404);
    if(data.index===undefined)return {id:head.id,bytes:head.bytes,chunks:head.next};
    if(!Number.isInteger(data.index)||data.index<0||data.index>=head.next)throw fail('Invalid banner chunk');
    return {index:data.index,data:await storage.get(key(owner,head.id,data.index))};
  }
  if(action==='banner-put'){
    if(head!==state.pending||head.complete)throw fail('Banner already accepted',409);
    if(!Number.isInteger(data.index)||data.index<0||data.index>head.next||data.index>=Math.ceil(head.bytes/CHUNK)||typeof data.data!=='string'||data.data.length>87412||!/^[A-Za-z0-9+/]+={0,2}$/.test(data.data))throw fail('Invalid banner chunk');
    const bytes=Buffer.from(data.data,'base64'),expected=Math.min(CHUNK,head.bytes-data.index*CHUNK)+16;
    if(bytes.length!==expected||bytes.toString('base64')!==data.data)throw fail('Invalid encrypted banner length');
    const part=key(owner,head.id,data.index);
    if(data.index<head.next){if(await storage.get(part)!==data.data)throw fail('Banner chunk changed',409);return {next:head.next};}
    head.next++;
    await storage.transaction(async tx=>{await tx.put(part,data.data);await tx.put(`banners:${owner}`,state);});
    return {next:head.next};
  }
  if(action==='banner-commit'){
    if(head.next!==Math.ceil(head.bytes/CHUNK))throw fail('Banner upload incomplete',409);
    head.complete=true;await storage.put(`banners:${owner}`,state);return {ok:true};
  }
  if(action==='banner-activate'){
    if(!head.complete)throw fail('Banner upload incomplete',409);
    if(head===state.current)return {ok:true};
    if(head!==state.pending)throw fail('Select a new banner before saving',409);
    // One previous version permits rollback if the local vault save fails and
    // gives already-shared profiles a fallback until their metadata refreshes.
    await storage.transaction(async tx=>{await discard(tx,owner,state.previous);state.previous=state.current;state.current=head;state.pending=null;await tx.put(`banners:${owner}`,state);});
    return {ok:true};
  }
  if(action==='banner-remove'){
    await clearBanners(storage,owner);return {ok:true};
  }
  throw fail('Invalid banner operation');
}
