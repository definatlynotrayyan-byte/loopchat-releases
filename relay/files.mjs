// Encrypted chunks live in a separate SQLite Durable Object per attachment.
// This object has no public route: only the authenticated directory invokes it.
import {createHash} from 'node:crypto';
const token = /^[A-Za-z0-9_-]{24}$/;
const identity = /^[a-f0-9]{64}$/;
const CHUNK = 65536;
const BATCH_CHUNKS = 4;
const RETENTION = 7 * 86400000;
const response = (value, status=200) => Response.json(value,{status,headers:{'Cache-Control':'no-store'}});
const failure = (message,status=400) => Object.assign(new Error(message),{status});
function decodeChunk(manifest,chunk) {
  if(!Number.isSafeInteger(chunk?.index)||chunk.index<0||chunk.index>=manifest.chunks)throw failure('Invalid chunk index');
  if(typeof chunk.data!=='string'||chunk.data.length>87412||!/^[A-Za-z0-9+/]+={0,2}$/.test(chunk.data))throw failure('Invalid encrypted chunk');
  const bytes=Buffer.from(chunk.data,'base64'),size=chunk.index===manifest.chunks-1?manifest.bytes-chunk.index*CHUNK:CHUNK;
  if(bytes.length!==size+16||bytes.toString('base64')!==chunk.data)throw failure('Invalid encrypted chunk length');
  return bytes;
}

export class LoopFiles {
  constructor(ctx, env={}) { this.ctx=ctx; this.env=env; this.capacity=Number(env.FILE_OBJECT_CAPACITY_BYTES ?? (env.FILE_PARTS ? 4*1024*1024*1024 : 768*1024*1024)); }
  async fetch(request) {
    return this.ctx.blockConcurrencyWhile(async()=>{
      try {
        if(request.method!=='POST') throw failure('Invalid file request');
        const {actor,action,data,blocked=[],communityAccess=false,cancelUnpublished=false}=await request.json();
        if(!identity.test(actor) || !token.test(data?.id) || !Array.isArray(blocked)) throw failure('Invalid file identity');
        return response(await this.handle(actor,action,data,blocked,communityAccess,cancelUnpublished));
      } catch(error) {return response({error:error.status?error.message:'File store unavailable'},error.status??503);}
    });
  }
  async handle(actor,action,data,blocked=[],communityAccess=false,cancelUnpublished=false) {
    const storage=this.ctx.storage, now=Date.now();
    let manifest=await storage.get('manifest');
    if(manifest && manifest.until<=now) throw failure('Attachment retention expired',410);
    if(action==='file-open') {
      if(data.community&&!communityAccess)throw failure('Community authorization required',403);
      if(!Number.isSafeInteger(data.bytes) || data.bytes<1 ||
        data.bytes>CHUNK*0xffffffff || !Array.isArray(data.recipients) ||
        data.recipients.length<(data.community?0:1) || data.recipients.length>(data.community?63:15) ||
        new Set(data.recipients).size!==data.recipients.length ||
        data.recipients.some(id=>!identity.test(id)||id===actor)) throw failure('Invalid file manifest');
      // Operational quota, separate from the protocol's file-size range.
      if(data.bytes + Math.ceil(data.bytes/CHUNK)*1024 > this.capacity) throw failure('Attachment exceeds this free host\'s available storage capacity',507);
      if(manifest) {
        if(manifest.owner!==actor || manifest.id!==data.id || manifest.bytes!==data.bytes ||
          JSON.stringify(manifest.community??null)!==JSON.stringify(data.community??null)||
          !manifest.community&&JSON.stringify(manifest.recipients)!==JSON.stringify(data.recipients)) throw failure('File identifier occupied',409);
        return {next:manifest.next,complete:manifest.complete,until:manifest.until,capacity:this.capacity,batchSize:BATCH_CHUNKS};
      }
      manifest={id:data.id,owner:actor,recipients:data.recipients,bytes:data.bytes,...(data.community?{community:data.community}:{}),
        chunks:Math.ceil(data.bytes/CHUNK),next:0,complete:false,until:now+RETENTION};
      await storage.put('manifest',manifest);
      await storage.setAlarm(manifest.until);
      return {next:0,complete:false,until:manifest.until,capacity:this.capacity,batchSize:BATCH_CHUNKS};
    }
    if(!manifest || manifest.id!==data.id) throw failure('Attachment unavailable',404);
    if(blocked.includes(manifest.owner)) throw failure('Attachment unavailable',404);
    if(action==='file-status' || action==='file-put' || action==='file-commit' || action==='file-cancel') {
      if(actor!==manifest.owner) throw failure('File owner required',403);
    } else if(action==='file-get') {
      if(manifest.community?!communityAccess:actor!==manifest.owner && !manifest.recipients.includes(actor)) throw failure('Not an attachment recipient',403);
    } else throw failure('Invalid file operation');
    if(action==='file-status') return {next:manifest.next,complete:manifest.complete,until:manifest.until};
    if(action==='file-cancel') {
      if(manifest.complete&&!(manifest.community&&communityAccess&&cancelUnpublished)) throw failure('Accepted attachments cannot be cancelled as unfinished uploads',409);
      await this.deleteParts(manifest);await storage.deleteAll();await storage.deleteAlarm();return {ok:true};
    }
    if(action==='file-commit') {
      if(manifest.next!==manifest.chunks) throw failure('Upload is incomplete',409);
      manifest.complete=true; await storage.put('manifest',manifest);
      return {ok:true,until:manifest.until};
    }
    if(action==='file-put'&&data.chunks!==undefined) {
      if(!Array.isArray(data.chunks)||data.chunks.length<1||data.chunks.length>BATCH_CHUNKS)throw failure('Invalid encrypted chunk batch');
      // Validate the entire bounded batch before writing. Durable progress is
      // still per chunk, so a failed segment resumes from its exact checkpoint.
      for(const [offset,chunk] of data.chunks.entries()) {
        decodeChunk(manifest,chunk);
        if(chunk.index!==data.chunks[0].index+offset)throw failure('Invalid batch order');
      }
      let result;
      for(const chunk of data.chunks)result=await this.handle(actor,action,{id:data.id,index:chunk.index,data:chunk.data},blocked,communityAccess,cancelUnpublished);
      return result;
    }
    if(!Number.isSafeInteger(data.index) || data.index<0 || data.index>=manifest.chunks) throw failure('Invalid chunk index');
    const key=`chunk:${data.index.toString().padStart(10,'0')}`;
    if(action==='file-get') {
      if(!manifest.complete) throw failure('Upload is incomplete',409);
      if(data.count!==undefined) {
        if(!Number.isInteger(data.count)||data.count<1||data.count>BATCH_CHUNKS)throw failure('Invalid download batch');
        const chunks=[];
        for(let index=data.index;index<Math.min(manifest.chunks,data.index+data.count);index++) {
          chunks.push(await this.handle(actor,action,{id:data.id,index},blocked,communityAccess,cancelUnpublished));
        }
        return {chunks,next:data.index+chunks.length};
      }
      const bytes=this.env.FILE_PARTS ? await this.part(manifest,'get',data.index) : await storage.get(key);
      if(!bytes) throw failure('Chunk unavailable',503);
      return {data:Buffer.from(bytes).toString('base64'),index:data.index};
    }
    const bytes=decodeChunk(manifest,data);
    if(data.index<manifest.next) {
      const previous=this.env.FILE_PARTS ? await this.part(manifest,'get',data.index) : await storage.get(key);
      if(!previous || createHash('sha256').update(previous).digest('hex')!==createHash('sha256').update(bytes).digest('hex')) throw failure('Conflicting encrypted chunk',409);
      return {next:manifest.next};
    }
    if(manifest.complete || data.index!==manifest.next) throw failure('Resume from the confirmed chunk',409);
    if(this.env.FILE_PARTS) await this.part(manifest,'put',data.index,bytes);
    manifest.next++;
    await storage.transaction(async tx=>{await tx.put(this.env.FILE_PARTS?{manifest}:{[key]:new Uint8Array(bytes),manifest});});
    return {next:manifest.next};
  }
  async part(manifest,action,index,bytes) {
    const segment=Math.floor(index/4096);
    const result=await this.env.FILE_PARTS.getByName(`${manifest.id}:${segment}`).fetch(new Request('https://loopchat.internal/part',{method:'POST',body:JSON.stringify({id:manifest.id,owner:manifest.owner,until:manifest.until,action,index:index%4096,...(bytes?{data:Buffer.from(bytes).toString('base64')}:{})})}));
    const response=await result.json();
    if(result.status!==200) throw failure('Attachment segment unavailable',result.status);
    return action==='get'?Buffer.from(response.data,'base64'):null;
  }
  async deleteParts(manifest) {
    if(!this.env.FILE_PARTS) return;
    for(let n=0;n<Math.ceil(manifest.chunks/4096);n++) {
      const result=await this.env.FILE_PARTS.getByName(`${manifest.id}:${n}`).fetch(new Request('https://loopchat.internal/part',{method:'POST',body:JSON.stringify({id:manifest.id,owner:manifest.owner,until:manifest.until,action:'delete',index:0})}));
      if(result.status!==200) throw failure('Attachment cleanup will be retried',503);
    }
  }
  async alarm() {const m=await this.ctx.storage.get('manifest');if(m && m.until<=Date.now()) {await this.deleteParts(m);await this.ctx.storage.deleteAll();}}
}

// 256 MiB plaintext per segment keeps each SQLite object safely below the free
// plan's physical 1 GiB object limit. The coordinator applies account capacity.
export class LoopFilePart {
  constructor(ctx){this.ctx=ctx;}
  async fetch(request){return this.ctx.blockConcurrencyWhile(async()=>{
    try{
      const data=await request.json();
      if(!token.test(data.id??'')||!identity.test(data.owner??'')||!Number.isSafeInteger(data.until)||!Number.isInteger(data.index)||data.index<0||data.index>=4096) throw failure('Invalid internal file segment');
      const storage=this.ctx.storage, header=await storage.get('header');
      if(header && (header.id!==data.id || header.owner!==data.owner || header.until!==data.until)) throw failure('Conflicting file segment',409);
      if(data.action==='delete'){await storage.deleteAll();await storage.deleteAlarm();return response({ok:true});}
      if(data.until<=Date.now()) throw failure('Attachment retention expired',410);
      const key=`chunk:${data.index.toString().padStart(4,'0')}`;
      if(data.action==='get'){const bytes=await storage.get(key);if(!bytes)throw failure('Chunk unavailable',503);return response({data:Buffer.from(bytes).toString('base64')});}
      if(data.action!=='put'||typeof data.data!=='string'||data.data.length>87412)throw failure('Invalid segment chunk');
      const bytes=Buffer.from(data.data,'base64');
      if(bytes.length<17||bytes.length>CHUNK+16||bytes.toString('base64')!==data.data)throw failure('Invalid segment chunk length');
      const previous=await storage.get(key);
      if(previous && !Buffer.from(previous).equals(bytes))throw failure('Conflicting encrypted chunk',409);
      await storage.put({header:{id:data.id,owner:data.owner,until:data.until},[key]:new Uint8Array(bytes)});
      await storage.setAlarm(data.until);return response({ok:true});
    }catch(error){return response({error:error.status?error.message:'File segment unavailable'},error.status??503);}
  });}
  async alarm(){const header=await this.ctx.storage.get('header');if(header&&header.until<=Date.now())await this.ctx.storage.deleteAll();}
}
