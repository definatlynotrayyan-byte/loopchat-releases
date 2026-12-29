import {createHash,timingSafeEqual} from 'node:crypto';
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const json=value=>Response.json(value,{headers:{'Cache-Control':'no-store'}});
const hash=value=>createHash('sha256').update(value).digest('hex');
const hex=/^[a-f0-9]{64}$/;
const chunkSize=65536, maxBytes=16*1024*1024, capacity=128*1024*1024;
export function validateAccount(record) {
  if(!record || Object.keys(record).sort().join(',')!=='createdAt,kdf,passwordProtected,salt,username,v,wrapped' || record.v!==4 || record.passwordProtected!==true || record.kdf!=='argon2id-19MiB-t2-p1' || !/^[a-z0-9_]{3,24}$/.test(record.username??'') || !Number.isSafeInteger(record.createdAt) || typeof record.salt!=='string' || !/^[A-Za-z0-9+/]{22}==$/.test(record.salt) || typeof record.wrapped!=='string' || record.wrapped.length<100 || record.wrapped.length>12000 || !/^[A-Za-z0-9+/]+={0,2}$/.test(record.wrapped)) throw fail('Invalid encrypted account');
}
export async function accountPublic(service,action,data,ip) {
  if(!data || !/^[a-z0-9_]{3,24}$/.test(data.username??'') || Object.keys(data).length!==(action==='account-info'?1:2)) throw fail('Invalid login request');
  // A separate bounded IP throttle prevents password guessing from exhausting
  // the normal messaging allowance. It never locks a username for other IPs.
  const key=`login:${ip}`,now=Date.now(),rate=service.loginRates.get(key)??{count:0,until:now+60000};
  if(rate.until<=now){rate.count=0;rate.until=now+60000;}
  if(++rate.count>20 || (!service.loginRates.has(key)&&service.loginRates.size>=2048)) throw fail('Too many login attempts. Try again in a minute.',429);
  service.loginRates.set(key,rate);
  for(const [k,v] of service.loginRates)if(v.until<now)service.loginRates.delete(k);
  const s=service.ctx.storage,user=await s.get(`user:${data.username}`),saved=user?await s.get(`account:${user.id}`):null;
  if(!saved) throw fail('No online backup exists for this username. It must be enabled before uninstalling.',404);
  if(action==='account-info')return json({username:saved.record.username,salt:saved.record.salt,kdf:saved.record.kdf});
  if(!hex.test(data.token??'') || !timingSafeEqual(Buffer.from(hash(data.token),'hex'),Buffer.from(saved.authHash,'hex'))) throw fail('Username or password is incorrect.',401);
  return json({record:saved.record,identity:user.id,certificate:user.certificate});
}
export async function accountRequest(service,user,data,action) {
  const s=service.ctx.storage,id=user.id,key=`account-stage:${id}`,current=await s.get(`account:${id}`);
  if(action==='account-get') {
    if(!current)throw fail('Account backup unavailable',404);
    if(data.index===undefined)return json({id:current.id,bytes:current.bytes,hash:current.hash,savedAt:current.savedAt});
    if(data.id!==current.id)throw fail('Backup changed; retry login',409);
    if(!Number.isInteger(data.index)||data.index<0||data.index>=Math.ceil(current.bytes/chunkSize))throw fail('Invalid backup part');
    const part=await s.get(`account-part:${id}:${current.id}:${data.index}`);
    if(typeof part!=='string')throw fail('Backup incomplete',503);
    return json({data:part});
  }
  if(action==='account-open') {
    validateAccount(data.record);
    if(!/^[A-Za-z0-9_-]{24}$/.test(data.id??'')||!hex.test(data.hash??'')||!hex.test(data.authHash??'')||!Number.isInteger(data.bytes)||data.bytes<28||data.bytes>maxBytes)throw fail('Backup must fit within 16 MB');
    const stage=await s.get(key);
    if(current?.id===data.id)return json({next:Math.ceil(current.bytes/chunkSize),complete:true});
    if(stage?.id===data.id) {
      if(stage.hash!==data.hash||stage.bytes!==data.bytes||stage.authHash!==data.authHash||JSON.stringify(stage.record)!==JSON.stringify(data.record))throw fail('Backup changed',409);
      return json({next:stage.next,complete:false});
    }
    await s.transaction(async t=>{
      const used=await t.get('account-bytes')??0;
      if(used-(stage?.bytes??0)+data.bytes>capacity)throw fail('Free backup storage is full. Your local data is safe.',507);
      if(stage)await removeParts(t,id,stage);
      await t.put('account-bytes',used-(stage?.bytes??0)+data.bytes);
      await t.put(key,{...data,next:0});
    });
    return json({next:0,complete:false});
  }
  const stage=await s.get(key);
  if(!stage||data.id!==stage.id) {
    if(action==='account-commit'&&data.id===current?.id)return json({ok:true,savedAt:current.savedAt});
    throw fail('Backup upload unavailable',404);
  }
  if(action==='account-put') {
    if(!Number.isInteger(data.index)||data.index<0||data.index>stage.next||data.index>=Math.ceil(stage.bytes/chunkSize)||typeof data.data!=='string'||data.data.length>87384||!/^[A-Za-z0-9+/]+={0,2}$/.test(data.data))throw fail('Invalid backup part');
    const bytes=Buffer.from(data.data,'base64');
    if(bytes.length!==Math.min(chunkSize,stage.bytes-data.index*chunkSize)||bytes.toString('base64')!==data.data)throw fail('Invalid backup part size');
    const partKey=`account-part:${id}:${stage.id}:${data.index}`;
    if(data.index<stage.next) {
      if(await s.get(partKey)!==data.data)throw fail('Backup part changed',409);
    }else await s.transaction(async t=>{await t.put(partKey,data.data);await t.put(key,{...stage,next:stage.next+1});});
    return json({ok:true});
  }
  if(action!=='account-commit'||stage.next!==Math.ceil(stage.bytes/chunkSize))throw fail('Backup upload incomplete',409);
  const digest=createHash('sha256');
  for(let i=0;i<stage.next;i++)digest.update(Buffer.from(await s.get(`account-part:${id}:${stage.id}:${i}`),'base64'));
  if(digest.digest('hex')!==stage.hash)throw fail('Backup checksum mismatch',409);
  const savedAt=Date.now();
  await s.transaction(async t=>{
    if(current){await removeParts(t,id,current);await t.put('account-bytes',Math.max(0,(await t.get('account-bytes')??0)-current.bytes));}
    await t.put(`account:${id}`,{...stage,savedAt});await t.delete(key);
  });
  return json({ok:true,savedAt});
}
async function removeParts(s,id,row){for(let i=0;i<Math.ceil(row.bytes/chunkSize);i++)await s.delete(`account-part:${id}:${row.id}:${i}`);}
export async function clearAccount(s,id){
  let removed=0;
  for(const key of [`account:${id}`,`account-stage:${id}`]){const row=await s.get(key);if(row){removed+=row.bytes;await removeParts(s,id,row);await s.delete(key);}}
  if(removed)await s.put('account-bytes',Math.max(0,(await s.get('account-bytes')??0)-removed));
}
