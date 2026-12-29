import {createHash,randomBytes} from 'node:crypto';

// Server-owned media is access-controlled server content, not encrypted DM
// content. A downloaded permitted copy is re-encrypted by the client library.
const token=/^[A-Za-z0-9_-]{24}$/;
const hash=/^[a-f0-9]{64}$/;
const CHUNK=32768,TTL=30*60000;
export const expressionStorageBudget=128*1024*1024;
export const expressionServerBudget=32*1024*1024;
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const indexKey=s=>`server-expression-index:${s}`;
const blobKey=(s,a,i)=>`server-expression-chunk:${s}:${a}:${String(i).padStart(4,'0')}`;
const thumbKey=(s,a)=>`server-expression-thumb:${s}:${a}`;
const expiryKey=(s,a,until)=>`server-expression-expiry:${String(until).padStart(16,'0')}:${s}:${a}`;
const gcKey=(s,a)=>`server-expression-gc:${s}:${a}`;
const empty=()=>({revision:0,used:0,policy:{uploadRoles:[],useRoles:null,allowSave:true},assets:{}});
function text(v,n,blank=false){if(typeof v!=='string'||v.length>n||/[\x00-\x1f\x7f]/.test(v)||!blank&&!v.trim())throw fail('Invalid expression text');return v.trim();}
function fields(data,keys){if(Object.keys(data).some(k=>!['op','server',...keys].includes(k)))throw fail('Unknown expression field');}
function descriptor(a){const {next,until,charge,thumb,...value}=a;return value;}
function thumbnail(v){
  if(v===null)return null;
  if(!v||Object.keys(v).length!==2||typeof v.data!=='string'||v.data.length>87400||!hash.test(v.sha256??''))throw fail('Invalid expression preview');
  const b=Buffer.from(v.data,'base64');
  if(b.length<33||b.length>65536||b.toString('base64')!==v.data||!sniff(b,'image/png')||b.toString('ascii',12,16)!=='IHDR'||b.readUInt32BE(16)<1||b.readUInt32BE(16)>96||b.readUInt32BE(20)<1||b.readUInt32BE(20)>96||createHash('sha256').update(b).digest('hex')!==v.sha256)throw fail('Invalid expression preview');
  return v;
}
function roles(s,v,nullable=false){if(nullable&&v===null)return null;if(!Array.isArray(v)||v.length>64||new Set(v).size!==v.length||v.some(id=>typeof id!=='string'||id!=='everyone'&&!token.test(id)||!Object.hasOwn(s.roles,id)))throw fail('Choose current server roles');return [...v];}
function roleMatch(s,actor,ids){return ids===null||ids.includes('everyone')||s.members[actor].roles.some(id=>ids.includes(id));}
function access(s,actor,p,registry,mode){
  if(!s||s.deleted||!s.members[actor]||s.banned.includes(actor))throw fail('Server unavailable',403);
  const manager=p.has('manageServer');
  if(mode==='manage'){if(!manager)throw fail('Manage server permission required',403);return;}
  if(!p.has('react'))throw fail('Accept the server rules or ask a moderator for expression access',403);
  if(mode==='upload'){if(!manager&&!roleMatch(s,actor,registry.policy.uploadRoles))throw fail('You cannot upload server expressions',403);return;}
  if(!manager&&!roleMatch(s,actor,registry.policy.useRoles))throw fail('Your roles cannot use this server library',403);
  if(mode==='save'&&!registry.policy.allowSave)throw fail('This server does not allow external expression copies',403);
}
async function markGarbage(tx,s,a){await tx.put(gcKey(s,a.id),{server:s,asset:a.id,chunks:Math.ceil(a.bytes/CHUNK),next:0,charge:a.charge});await tx.delete(expiryKey(s,a.id,a.until));}
async function remove(tx,s,r,a){delete r.assets[a.id];r.used-=a.charge;await markGarbage(tx,s,a);}
function sniff(bytes,mime){
  const b=Buffer.from(bytes),starts=v=>b.length>=v.length&&b.subarray(0,v.length).equals(Buffer.from(v));
  switch(mime){
    case 'image/png':return starts([137,80,78,71,13,10,26,10]);
    case 'image/jpeg':return starts([255,216,255]);
    case 'image/gif':return b.toString('ascii',0,6)==='GIF87a'||b.toString('ascii',0,6)==='GIF89a';
    case 'image/webp':return b.toString('ascii',0,4)==='RIFF'&&b.toString('ascii',8,12)==='WEBP';
    case 'video/mp4':case 'audio/mp4':return b.toString('ascii',4,8)==='ftyp';
    case 'video/webm':return starts([26,69,223,163]);
    case 'audio/ogg':return b.toString('ascii',0,4)==='OggS';
    case 'audio/wav':return b.toString('ascii',0,4)==='RIFF'&&b.toString('ascii',8,12)==='WAVE';
    case 'audio/mpeg':return b.toString('ascii',0,3)==='ID3'||b.length>1&&b[0]===255&&(b[1]&224)===224;
    default:return false;
  }
}
const formats={emoji:['image/png','image/jpeg','image/gif','image/webp'],sticker:['image/png','image/jpeg','image/gif','image/webp'],gif:['image/gif'],clip:['video/mp4','video/webm'],sound:['audio/mpeg','audio/mp4','audio/ogg','audio/wav']};

export async function serverExpressionRequest(directory,actor,data,effective){
  const storage=directory.ctx.storage;let changed=false,answer;
  await storage.transaction(async tx=>{
    const s=await tx.get(`community:${data.server}`);
    if(!s||s.deleted||!s.members[actor]||s.banned.includes(actor))throw fail('Server unavailable',403);
    const p=effective(s,actor),r=await tx.get(indexKey(s.id))??empty(),now=Date.now();
    const manager=p.has('manageServer');
    const asset=()=>{if(!token.test(data.asset??''))throw fail('Invalid expression');const a=r.assets[data.asset];if(!a)throw fail('Expression was removed',404);return a;};
    if(data.op==='expression-list'){
      fields(data,['after']);access(s,actor,p,r,'use');
      if(data.after!==undefined&&!token.test(data.after))throw fail('Invalid expression cursor');
      const rows=Object.values(r.assets).filter(a=>a.state==='ready'||a.owner===actor).sort((a,b)=>a.id<b.id?-1:1).filter(a=>!data.after||a.id>data.after).slice(0,32);
      answer={revision:r.revision,used:r.used,budget:expressionServerBudget,policy:r.policy,canUpload:manager||roleMatch(s,actor,r.policy.uploadRoles),canManage:manager,canSave:r.policy.allowSave,assets:rows.map(descriptor),more:rows.length===32};return;
    }
    if(data.op==='expression-policy'){
      fields(data,['revision','uploadRoles','useRoles','allowSave']);access(s,actor,p,r,'manage');
      if(data.revision!==r.revision)throw fail('Library changed; refresh before editing',409);
      if(typeof data.allowSave!=='boolean')throw fail('Invalid sharing policy');
      r.policy={uploadRoles:roles(s,data.uploadRoles),useRoles:roles(s,data.useRoles,true),allowSave:data.allowSave};changed=true;
    }else if(data.op==='expression-begin'){
      fields(data,['asset','name','kind','mime','bytes','sha256','keywords','exportable','thumbnail']);access(s,actor,p,r,'upload');
      if(!token.test(data.asset??'')||typeof data.kind!=='string'||!Object.hasOwn(formats,data.kind)||!formats[data.kind].includes(data.mime)||!Number.isSafeInteger(data.bytes)||data.bytes<1||data.bytes>8*1024*1024||!hash.test(data.sha256??'')||typeof data.exportable!=='boolean'||!Array.isArray(data.keywords)||data.keywords.length>16)throw fail('Invalid expression media');
      const words=data.keywords.map(v=>text(v,32)),name=text(data.name,48);
      const thumb=thumbnail(data.thumbnail);
      const existing=r.assets[data.asset];
      if(existing){if(existing.owner!==actor||existing.sha256!==data.sha256||existing.bytes!==data.bytes||existing.mime!==data.mime||existing.kind!==data.kind)throw fail('Expression identifier occupied',409);answer={asset:descriptor(existing),next:existing.next};return;}
      if(await tx.get(`server-expression-reserved:${s.id}:${data.asset}`))throw fail('Use a new expression identifier',409);
      if(Object.values(r.assets).filter(a=>a.owner===actor&&a.state==='uploading').length>=3)throw fail('Finish or cancel a pending expression first',429);
      const charge=data.bytes+(thumb?Buffer.from(thumb.data,'base64').length:0)+1024,total=await tx.get('server-expression-storage')??0;
      if(r.used+charge>expressionServerBudget||total+charge>expressionStorageBudget)throw fail('Server expression storage is full; remove unused media first',507);
      const a={id:data.asset,owner:actor,name,kind:data.kind,mime:data.mime,bytes:data.bytes,sha256:data.sha256,keywords:words,exportable:data.exportable,state:'uploading',createdAt:now,updatedAt:now,next:0,until:now+TTL,charge};
      r.assets[a.id]=a;r.used+=charge;
      if(Buffer.byteLength(JSON.stringify(r))>100*1024)throw fail('Expression metadata storage is full; remove unused items first',507);
      await tx.put(`server-expression-reserved:${s.id}:${a.id}`,true);
      await tx.put('server-expression-storage',total+charge);
      if(thumb)await tx.put(thumbKey(s.id,a.id),thumb);
      await tx.put(expiryKey(s.id,a.id,a.until),{server:s.id,asset:a.id,until:a.until});
      answer={asset:descriptor(a),next:0};
    }else{
      const a=asset();
      switch(data.op){
        case 'expression-put':{
          fields(data,['asset','index','data']);access(s,actor,p,r,'upload');
          if(a.owner!==actor||a.state!=='uploading'||a.until<=now)throw fail('Expression upload unavailable',409);
          if(!Number.isInteger(data.index)||data.index<0||data.index>=Math.ceil(a.bytes/CHUNK)||typeof data.data!=='string'||data.data.length>43692||!/^[-A-Za-z0-9+/]+={0,2}$/.test(data.data))throw fail('Invalid expression chunk');
          const b=Buffer.from(data.data,'base64'),expected=Math.min(CHUNK,a.bytes-data.index*CHUNK);
          if(b.length!==expected||b.toString('base64')!==data.data)throw fail('Invalid expression chunk length');
          const key=blobKey(s.id,a.id,data.index);
          if(data.index<a.next){const old=await tx.get(key);if(!old||!Buffer.from(old).equals(b))throw fail('Conflicting expression chunk',409);}
          else{if(data.index!==a.next)throw fail('Resume from the confirmed chunk',409);await tx.put(key,new Uint8Array(b));a.next++;}
          answer={next:a.next};break;
        }
        case 'expression-commit':{
          fields(data,['asset']);access(s,actor,p,r,'upload');if(a.owner!==actor)throw fail('Uploader required',403);
          if(a.state==='ready'){answer={asset:descriptor(a)};return;}
          if(a.until<=now||a.next!==Math.ceil(a.bytes/CHUNK))throw fail('Expression upload is incomplete or expired',409);
          const digest=createHash('sha256');
          for(let i=0;i<a.next;i++){const b=await tx.get(blobKey(s.id,a.id,i));if(!b||i===0&&!sniff(b,a.mime))throw fail('Expression contents do not match the selected media',400);digest.update(b);}
          if(digest.digest('hex')!==a.sha256)throw fail('Expression checksum mismatch');
          a.state='ready';a.updatedAt=now;await tx.delete(expiryKey(s.id,a.id,a.until));changed=true;answer={asset:descriptor(a)};break;
        }
        case 'expression-get':{
          fields(data,['asset','index','purpose']);if(!['use','save'].includes(data.purpose))throw fail('Choose an expression purpose');access(s,actor,p,r,data.purpose);
          if(a.state!=='ready'||data.purpose==='save'&&!a.exportable)throw fail('This expression cannot be saved externally',403);
          if(!Number.isInteger(data.index)||data.index<0||data.index>=Math.ceil(a.bytes/CHUNK))throw fail('Invalid expression chunk');
          const bytes=await tx.get(blobKey(s.id,a.id,data.index));if(!bytes)throw fail('Expression bytes unavailable',503);
          answer={data:Buffer.from(bytes).toString('base64'),index:data.index,asset:descriptor(a)};return;
        }
        case 'expression-thumbnail':{
          fields(data,['asset']);access(s,actor,p,r,'use');if(a.state!=='ready'&&a.owner!==actor)throw fail('Expression unavailable',404);
          answer={thumbnail:await tx.get(thumbKey(s.id,a.id))??null};return;
        }
        case 'expression-edit':{
          fields(data,['asset','revision','name','keywords','exportable']);access(s,actor,p,r,'manage');
          if(data.revision!==r.revision)throw fail('Library changed; refresh before editing',409);
          if(!Array.isArray(data.keywords)||data.keywords.length>16||typeof data.exportable!=='boolean')throw fail('Invalid expression settings');
          a.name=text(data.name,48);a.keywords=data.keywords.map(v=>text(v,32));a.exportable=data.exportable;a.updatedAt=now;changed=true;answer={asset:descriptor(a)};break;
        }
        case 'expression-delete':{
          fields(data,['asset']);if(a.owner!==actor||a.state==='ready')access(s,actor,p,r,'manage');
          await remove(tx,s.id,r,a);changed=true;answer={ok:true};break;
        }
        default:throw fail('Unknown expression operation');
      }
    }
    if(changed){r.revision++;s.expressionRevision=r.revision;s.revision++;s.audit??=[];s.audit.push({id:randomBytes(18).toString('base64url'),actor,action:data.op,target:data.asset??null,at:now});s.audit=s.audit.slice(-200);await tx.put(`community:${s.id}`,s);}
    await tx.put(indexKey(s.id),r);answer={...answer,revision:r.revision};
  });
  if(data.op==='expression-begin')await directory.scheduleExpiry(Date.now()+TTL);
  if(data.op==='expression-delete')await directory.scheduleExpiry(Date.now()+1000);
  return {answer,changed};
}

export async function retireServerExpressions(storage,server){
  const r=await storage.get(indexKey(server));if(!r)return;
  for(const a of Object.values(r.assets))await markGarbage(storage,server,a);
  await storage.delete(indexKey(server));
}
export async function collectServerExpressions(storage,now=Date.now()){
  const expired=await storage.list({prefix:'server-expression-expiry:',limit:8});
  for(const [key,job]of expired){if(job.until>now)break;await storage.transaction(async tx=>{
    const r=await tx.get(indexKey(job.server)),a=r?.assets[job.asset];
    if(a&&a.state==='uploading'&&a.until===job.until){await remove(tx,job.server,r,a);await tx.put(indexKey(job.server),r);}
    await tx.delete(key);
  });}
  const jobs=await storage.list({prefix:'server-expression-gc:',limit:1});
  for(const [key,job]of jobs)await storage.transaction(async tx=>{
    const stop=Math.min(job.chunks,job.next+16);
    for(let i=job.next;i<stop;i++)await tx.delete(blobKey(job.server,job.asset,i));
    if(stop===job.chunks){await tx.delete(thumbKey(job.server,job.asset));await tx.delete(key);await tx.put('server-expression-storage',Math.max(0,(await tx.get('server-expression-storage')??0)-job.charge));}
    else await tx.put(key,{...job,next:stop});
  });
  const pending=await storage.list({prefix:'server-expression-expiry:',limit:1});
  return (await storage.list({prefix:'server-expression-gc:',limit:1})).size?now+1000:pending.size?[...pending.values()][0].until:Infinity;
}
