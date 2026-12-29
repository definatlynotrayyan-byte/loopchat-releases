import { X509Certificate, createHash, randomBytes, verify, timingSafeEqual } from 'node:crypto';
import { PushSender } from './push.mjs';
import {applePushPreferences,pushOptions} from './push_registration.mjs';
import {profileRequest,clearProfiles} from './profiles.mjs';
import {bannerRequest,clearBanners} from './banners.mjs';
import {accountPublic,accountRequest,clearAccount} from './accounts.mjs';
import {changeGroup} from './group_changes.mjs';
import {canonicalHandle,canonicalName,claimName,migrateLegacyName} from './names.mjs';
import {logout} from './logout.mjs';
import {communityRequest,removeCommunityAccount,collectCommunityGarbage,communityEventReminders} from './communities.mjs';
import {MediaService} from './media.mjs';
import {authorizeCommunityFile} from './community_files.mjs';
import {collectServerExpressions} from './server_expressions.mjs';
import {foregroundMail} from './mail_stream.mjs';
import {mailRpc} from './mail_rpc.mjs';
import {reenter} from './reentry.mjs';
import {memberContactAllowed,memberContactRequest,clearMemberContacts} from './member_contacts.mjs';

const username = /^[a-z0-9_]{3,24}$/;
const idPattern = /^[a-f0-9]{64}$/;
const token = () => randomBytes(18).toString('base64url');
const json = (value, status = 200) => Response.json(value, { status, headers: { 'Cache-Control': 'no-store' } });
const fail = (message, status = 400) => Object.assign(new Error(message), { status });
async function readJsonBody(request,limit) {
  if(Number(request.headers.get('Content-Length')??0)>limit)throw fail('Request too large',413);
  const reader=request.body?.getReader();if(!reader)throw fail('Missing request');
  let length=0;const parts=[];
  try{for(;;){const {value,done}=await reader.read();if(done)break;length+=value.length;if(length>limit)throw fail('Request too large',413);parts.push(value);}}
  finally{await reader.cancel();}
  try{return JSON.parse(Buffer.concat(parts).toString('utf8'));}catch{throw fail('Invalid request');}
}

// Public directory metadata and bounded, recipient-encrypted JWE packets.
// The server never receives the plaintext or a private messaging key.
export class LoopDirectory {
  constructor(ctx, env = {}) { this.ctx = ctx; this.env=env; this.challenges = new Map(); this.rates = new Map(); this.loginRates = new Map(); this.push = new PushSender(env.FCM_SERVICE_ACCOUNT); this.media=new MediaService(this);this.fileBodyReads=0; }
  checkRate(ip,now) {
    for(const [key,value] of this.rates)if(value.until<now)this.rates.delete(key);
    const rate=this.rates.get(ip)??{count:0,until:now+60000};
    if(++rate.count>600||(!this.rates.has(ip)&&this.rates.size>=2048))throw fail('Please try again shortly',429);
    this.rates.set(ip,rate);
  }
  nextChallenge(id,prefetched=false) {
    const now=Date.now();
    for(const [key,value] of this.challenges)if(value.until<now)this.challenges.delete(key);
    if(prefetched){
      // Older clients ignore this header. Do not let their unused prefetches
      // accumulate until they crowd out ordinary authentication challenges.
      const unused=[...this.challenges].filter(([,value])=>value.id===id&&value.prefetched);
      while(unused.length>=8)this.challenges.delete(unused.shift()[0]);
    }
    if(this.challenges.size>=2048)return null;
    const nonce=token();this.challenges.set(nonce,{id,until:now+120000,prefetched});return nonce;
  }
  async fetch(request) {
    let prepared;
    if(request.method==='POST'&&new URL(request.url).pathname==='/v2/directory/file-put') {
      // A slow network upload must not hold the directory input gate and stall
      // everybody's text, receipts or notifications. Bound body concurrency as
      // well as bytes; identity/nonce/access checks still run inside the gate.
      try{
        this.checkRate(request.headers.get('CF-Connecting-IP')??'local',Date.now());
        if(this.fileBodyReads>=8)throw fail('Attachment transfers are busy; retry shortly',429);
        this.fileBodyReads++;
        try{prepared={body:await readJsonBody(request,400000)};}
        finally{this.fileBodyReads--;}
      }catch(error){return json({error:error.status?error.message:'Directory unavailable'},error.status??503);}
    }
    // Expected validation errors must be caught inside the input gate. Letting
    // them escape resets a live Durable Object and discards its challenges.
    const authentication={};
    const result=await this.ctx.blockConcurrencyWhile(async () => {
      try {
        const value=await this.handle(request,authentication,prepared);
        if(authentication.mediaScope)await this.media.reconcile(authentication.mediaScope);
        // A fresh one-use, identity-bound challenge saves the next HTTP round
        // trip. Reaching the cache limit must never fail an already committed
        // operation. Old clients ignore this optional response header.
        if(authentication.id)authentication.next=this.nextChallenge(authentication.id,true);
        return value;
      }
      catch (error) { return json({ error: error.status ? error.message : 'Directory unavailable' }, error.status ?? 503); }
    });
    try{
      if(this.media.dirty)this.ctx.waitUntil?.(this.media.drain().catch(()=>{}));
      const response=result.outsideGate ? await result.outsideGate() : result;
      if(response.status===200 && authentication.next){
        const headers=new Headers(response.headers);headers.set('X-LoopChat-Nonce',authentication.next);
        return new Response(response.body,{status:response.status,statusText:response.statusText,headers});
      }
      return response;
    }catch(error){return json({error:error.status?error.message:'Directory unavailable'},error.status??503);}
  }
  async handle(request,authentication={},prepared) {
    const path = new URL(request.url).pathname;
    if(request.method==='GET' && path==='/v2/directory/health')return json({service:'LoopChat',version:'0.26.8',protocol:2,groupAdministration:true,encryptedAccountBackups:true,communityFeatures:['discovery-v2','roles-v2','mentions-v1','animated-branding-v1']});
    const alertRoute = path.match(/^\/v2\/directory\/(alerts|events)\/([a-f0-9]{64})$/);
    if (alertRoute) return this.alertConnection(request,alertRoute[2],alertRoute[1]==='events');
    if (request.method !== 'POST' || !/^\/v2\/directory\/(member-open|member-sync|media|banner-open|banner-put|banner-commit|banner-activate|banner-remove|banner-get|community|challenge|register|sync|resolve|request|decide|contact|account-info|account-login|account-open|account-put|account-commit|account-get|unregister|delete|push-token|notify|mail-send|mail-fetch|mail-ack|mail-status|background-token|group-set|group-get|group-change|identity-set|cancel-request|session-logout|profile-open|profile-put|profile-get|profile-commit|file-open|file-status|file-put|file-get|file-commit|file-cancel)$/.test(path)) throw fail('Invalid directory request');
    const limit = path.endsWith('/community') ? 4*1024*1024 : path.endsWith('/file-put') ? 400000 : path.endsWith('/file-open') ? 125000 : (path.endsWith('/account-put')||path.endsWith('/banner-put')) ? 125000 : (path.endsWith('/mail-send')||path.endsWith('/profile-put')) ? 65536 : 16384;
    const now = Date.now(), ip = request.headers.get('CF-Connecting-IP') ?? 'local';
    if(!prepared)this.checkRate(ip,now);
    const body=prepared?prepared.body:await readJsonBody(request,limit);
    if(path.endsWith('/account-info')||path.endsWith('/account-login'))return accountPublic(this,path.split('/').at(-1),body,ip);
    if (!body || typeof body.certificate !== 'string' || body.certificate.length > 8192) throw fail('Invalid identity');
    let certificate;
    try { certificate = new X509Certificate(body.certificate); } catch { throw fail('Invalid identity'); }
    if (certificate.publicKey.asymmetricKeyType !== 'rsa' || certificate.publicKey.asymmetricKeyDetails.modulusLength !== 2048 || !certificate.verify(certificate.publicKey)) throw fail('Invalid identity');
    const id = createHash('sha256').update(certificate.raw).digest('hex');
    if(path.endsWith('/session-logout')){const result=await logout(this,request,body,certificate,id);await this.media.removeAccount(id);return json(result);}
    if (path.endsWith('/delete')) {
      // Irrevocable, delete-only authorization signed before local keys are
      // erased. Replays are safe; it cannot authenticate any other operation.
      if (Object.keys(body).length !== 3 || typeof body.payload !== 'string' || body.payload.length > 4096 ||
          typeof body.signature !== 'string' || !/^[A-Za-z0-9+/]{342}==$/.test(body.signature) ||
          !verify('RSA-SHA256', Buffer.from(`LoopChat directory deletion v1\n/v2/directory/delete\n${body.payload}`), certificate.publicKey, Buffer.from(body.signature, 'base64'))) throw fail('Invalid deletion authorization',401);
      let data; try { data = JSON.parse(body.payload); } catch { throw fail('Invalid deletion request'); }
      if (!data || Object.keys(data).length !== 3 || data.identity !== id || data.decision !== 'delete' || data.audience !== new URL(request.url).origin) throw fail('Invalid deletion request');
      await this.ctx.storage.transaction(async storage => {
        const owned = await storage.get(`identity:${id}`);
        const user = owned ? await storage.get(`user:${owned}`) : null;
        if (user && user.id !== id) throw fail('Identity mismatch');
        // Permanent key revocation also stops an in-flight old registration.
        await storage.put(`deleted:${id}`, true);
        if (user) await this.removeUser(user, storage);
      });
      await this.media.removeAccount(id);
      await this.scheduleExpiry(Date.now()+1000);
      return json({ ok:true, identity:id });
    }
    if (Date.parse(certificate.validFrom) > now || Date.parse(certificate.validTo) < now) throw fail('Invalid identity');
    if (path.endsWith('/challenge')) {
      const nonce=this.nextChallenge(id);
      if(!nonce)throw fail('Please try again shortly',429);
      return json({ nonce });
    }
    const challenge = this.challenges.get(body.nonce); this.challenges.delete(body.nonce);
    if (!challenge || challenge.id !== id || challenge.until < now || typeof body.payload !== 'string' || body.payload.length > limit-8192 || typeof body.signature !== 'string' || !/^[A-Za-z0-9+/]{342}==$/.test(body.signature)) throw fail('Authentication expired', 401);
    const signed = `LoopChat directory v1\n${body.nonce}\n${path}\n${body.payload}`;
    if (!verify('RSA-SHA256', Buffer.from(signed), certificate.publicKey, Buffer.from(body.signature, 'base64'))) throw fail('Authentication failed', 401);
    authentication.id=id;
    let data; try { data = JSON.parse(body.payload); } catch { throw fail('Invalid request'); }
    if (!data || typeof data !== 'object' || Array.isArray(data)) throw fail('Invalid request');
    const storage = this.ctx.storage;
    const owned = await storage.get(`identity:${id}`);
    let user = owned ? await storage.get(`user:${owned}`) : null;
    if (path.endsWith('/register')) {
      if (await storage.get(`deleted:${id}`)) throw fail('This device identity was deleted. Create a new account.',410);
      const name = canonicalHandle(data.username,{allowReserved:owned===data.username});
      if(data.capabilities!==undefined && (!Array.isArray(data.capabilities)||data.capabilities.length>12||new Set(data.capabilities).size!==data.capabilities.length||data.capabilities.some(c=>typeof c!=='string'||!/^[a-z0-9-]{1,32}$/.test(c)))) throw fail('Invalid device capabilities');
      if (typeof name !== 'string' || !username.test(name)) throw fail('Use 3Ã¢â‚¬â€œ24 letters, numbers or underscores');
      const existing = await storage.get(`user:${name}`);
      if (existing && existing.id !== id) throw fail('That online username is taken. Choose another.', 409);
      if (user && owned !== name) throw fail('Online username already registered', 409);
      if (!user) {
        const count = await storage.get('userCount') ?? 0;
        if (count >= 10000) throw fail('Directory capacity reached', 503);
        const display=canonicalName(data.displayName??name),claimed=await storage.get(`display:${display.key}`);
        if(claimed && claimed!==id)throw fail('That display name is already taken. Choose another username.',409);
        user = { username: name, id, certificate: body.certificate, requests: [], blocked: [],displayName:display.name,displayKey:display.key,displayNameConfirmed:data.displayName!==undefined };
        await storage.put({ [`user:${name}`]: user, [`identity:${id}`]: name, userCount: count + 1,[`display:${display.key}`]:id });
      }
      if(data.capabilities!==undefined) {user.capabilities=data.capabilities;user.capabilityProof={certificate:body.certificate,nonce:body.nonce,payload:body.payload,signature:body.signature};await storage.put(`user:${name}`,user);}
      user=await migrateLegacyName(storage,user,data.displayName);
      return json({ username: user.username, id, displayName:user.displayName,displayNameReview:user.displayNameReview===true });
    }
    if (!user || !idPattern.test(user.id)) throw fail('Register your online username first', 401);
    if(path.endsWith('/media')){const result=await this.media.request(user,data);return result.outsideGate?result:json(result);}
    if(path.endsWith('/community')){
      const result=await communityRequest(this,user,data);
      // Registry bytes do not change call authorization. Avoid reconciling all
      // server calls on every thumbnail/chunk; role/member changes still do.
      if(!data.op.startsWith('expression-')&&!['sync','get','channel','messages','ack','receipts','receipt-updates','discover','audit','invite-preview','safety-get','word-list','report-list','integration-list','integration-events'].includes(data.op))authentication.mediaScope={kind:'channel',id:data.server??result.server?.id};
      return json(result);
    }
    if(path.endsWith('/contact')&&data.action!=='unblock')authentication.mediaScope={kind:'account',id};
    if(path.endsWith('/group-set')||path.endsWith('/group-change'))authentication.mediaScope={kind:'group',id:data.id};
    if(path.includes('/account-'))return accountRequest(this,user,data,path.split('/').at(-1));
    if(path.endsWith('/contact')) {
      if(Object.keys(data).length!==2||!idPattern.test(data.peer??'')||data.peer===id||!['remove','block','unblock'].includes(data.action))throw fail('Invalid contact action');
      await storage.transaction(async s=>{
        const latest=await s.get(`user:${user.username}`);
        if(data.action==='unblock'){latest.blocked=latest.blocked.filter(peer=>peer!==data.peer);}
        else {
          if(data.action==='block'&&!latest.blocked.includes(data.peer)){if(latest.blocked.length>=256)throw fail('Block limit reached');latest.blocked.push(data.peer);}
          const peerName=await s.get(`identity:${data.peer}`),peer=peerName?await s.get(`user:${peerName}`):null;
          for(const requestId of [...latest.requests]) {
            const row=await s.get(`request:${requestId}`);
            if(!row||![row.from,row.to].includes(data.peer))continue;
            latest.requests=latest.requests.filter(r=>r!==requestId);
            if(peer)peer.requests=peer.requests.filter(r=>r!==requestId);
            await s.delete(`request:${requestId}`);
          }
          if(peer)await s.put(`user:${peerName}`,peer);
        }
        await s.put(`user:${user.username}`,latest);
      });
      return json({ok:true});
    }
    if(path.endsWith('/identity-set')){if(Object.keys(data).length!==1)throw fail('Invalid identity update');return json(await claimName(storage,user,data.displayName));}
    if(path.endsWith('/group-change'))return json(await changeGroup(this,user,data,{certificate:body.certificate,nonce:body.nonce,payload:body.payload,signature:body.signature}));
    if(path.includes('/banner-'))return json(await bannerRequest(this,user,data,path.split('/').at(-1)));
    if(path.includes('/profile-'))return profileRequest(this,user,data,path.split('/').at(-1));
    if(path.endsWith('/member-open')||path.endsWith('/member-sync'))return json(await memberContactRequest(this,user,data,path.split('/').at(-1)));
    if(path.endsWith('/group-set')) {
      if(Object.keys(data).length!==5 || !/^[A-Za-z0-9_-]{24}$/.test(data.id??'') || data.owner!==id || !Number.isSafeInteger(data.revision) || data.revision<1 || data.revision>2147483647 || !Array.isArray(data.members) || data.members.length<1 || data.members.length>16 || new Set(data.members).size!==data.members.length || !data.members.includes(id) || data.members.some(m=>!idPattern.test(m)) || !Array.isArray(data.admins) || new Set(data.admins).size!==data.admins.length || data.admins.some(m=>m===id||!data.members.includes(m))) throw fail('Invalid group authority');
      const current=await storage.get(`group:${data.id}`);
      if(data.members.length>15 && (!current || data.members.some(member=>!current.members.includes(member)))) throw fail('Group chats fit 15 people, including you');
      const ownedGroups=await storage.get(`owned-groups:${id}`)??[];
      if(!current && (ownedGroups.length>=32 || (await storage.get('groupCount')??0)>=4096)) throw fail('Group capacity reached',429);
      if(current?.deleted)throw fail('Group was deleted',410);
      if(current && current.owner!==id) throw fail('Only the group owner changes membership and roles',403);
      if(current?.revision===data.revision && JSON.stringify(current.members)===JSON.stringify(data.members) && JSON.stringify(current.admins)===JSON.stringify(data.admins)) return json({proof:current.proof});
      if(data.revision!==(current?.revision??0)+1) throw fail('Group changed; refresh before editing',409);
      const certificates={};
      for(const peerId of data.members) {
        const peerName=await storage.get(`identity:${peerId}`),peer=peerName?await storage.get(`user:${peerName}`):null;
        if(!peer || peer.blocked.includes(id) || user.blocked.includes(peerId)) throw fail('Group member unavailable',404);
        if(current?.banned?.includes(peerId))throw fail('Unban this user before inviting them again',403);
        if(!peer.capabilities?.includes('groups-v1')) throw fail('Group members need the LoopChat group update',426);
        if(peerId!==id && !current?.members.includes(peerId)) {
          let accepted=false;for(const requestId of user.requests){const row=await storage.get(`request:${requestId}`);if(row?.status==='accepted'&&((row.from===id&&row.to===peerId)||(row.to===id&&row.from===peerId))){accepted=true;break;}}
          if(!accepted) throw fail('New group members need the owner\'s approved invitation',403);
        }
        certificates[peerId]=peer.certificate;
      }
      const proof={certificate:body.certificate,nonce:body.nonce,payload:body.payload,signature:body.signature};
      await storage.transaction(async tx=>{
        await tx.put(`group:${data.id}`,{...data,certificates,proof,banned:current?.banned??[]});
        if(!current){await tx.put(`owned-groups:${id}`,[...ownedGroups,data.id]);await tx.put('groupCount',(await tx.get('groupCount')??0)+1);}
      });
      return json({proof});
    }
    if(path.endsWith('/group-get')) {
      if(!/^[A-Za-z0-9_-]{24}$/.test(data.id??'')) throw fail('Invalid group');
      const group=await storage.get(`group:${data.id}`);
      if(!group)throw fail('Group is not registered yet',404);
      if(group.deleted)throw fail('Group was deleted',410);
      if(!group.members.includes(id)) throw fail('Group unavailable',403);
      const registrations={};
      for(const member of group.members){const name=await storage.get(`identity:${member}`),peer=name?await storage.get(`user:${name}`):null;if(peer?.capabilityProof)registrations[member]=peer.capabilityProof;}
      return json({proof:group.proof,certificates:group.certificates,registrations,banned:group.banned??[]});
    }
    if(path.endsWith('/mail-status')) {
      if(!idPattern.test(data.peer??'')||!/^[A-Za-z0-9_-]{24}$/.test(data.id??''))throw fail('Invalid message status');
      const row=await storage.get(`mail:${data.peer}:${data.id}`)??await storage.get(`mail-history:${data.peer}:${data.id}`);
      if(!row||row.from!==id)throw fail('Message has not been accepted',404);
      return json({ok:true,receivedAt:row.receivedAt,sequence:row.sequence,...(row.group?{group:row.group,groupRevision:row.groupRevision}:{}),hash:row.hash??createHash('sha256').update(row.envelope).digest('hex')});
    }
    if(path.includes('/file-')) {
      let reservationCreated=false;
      const existingLease=(await storage.get('file-leases')??{})[data.id];
      if(existingLease?.community&&path.endsWith('/file-cancel')&&existingLease.owner===id){
        if(existingLease.message)throw fail('Accepted attachments cannot be cancelled as unfinished uploads',409);
        const leases=await storage.get('file-leases');leases[data.id].cancelled=true;await storage.put('file-leases',leases);
      }
      if(existingLease?.community && !(path.endsWith('/file-cancel')&&existingLease.owner===id))await authorizeCommunityFile(this,id,existingLease,path.split('/').at(-1),data);
      if(existingLease?.group && !path.endsWith('/file-cancel')) {
        const group=await storage.get(`group:${existingLease.group}`);
        if(!group || group.deleted || !group.members.includes(id) || !group.members.includes(existingLease.owner))throw fail('Group attachment access was revoked',403);
      }
      if(!this.env.FILES) throw fail('Encrypted file storage needs the publisher backend update',503);
      if(!/^[A-Za-z0-9_-]{24}$/.test(data.id??'')) throw fail('Invalid file identifier');
      if(path.endsWith('/file-get')) {
        const ownerId=await storage.get(`file-owner:${data.id}`);
        const ownerName=ownerId?await storage.get(`identity:${ownerId}`):null;
        const owner=ownerName?await storage.get(`user:${ownerName}`):null;
        if(!owner || owner.blocked.includes(id) || user.blocked.includes(ownerId)) throw fail('Attachment unavailable',404);
      }
      if(path.endsWith('/file-open')) {
        if(!Array.isArray(data.recipients) || data.recipients.length<(data.community?0:1) || (data.community ? Buffer.byteLength(JSON.stringify(data.recipients),'utf8')>64*1024 : data.recipients.length>15) || new Set(data.recipients).size!==data.recipients.length || data.recipients.some(peer=>!idPattern.test(peer)||peer===id)) throw fail('Invalid recipients');
        if(data.community)await authorizeCommunityFile(this,id,{owner:id,community:data.community},'file-open',data);
        let group=null;
        if(data.group!==undefined){
          if(!/^[A-Za-z0-9_-]{24}$/.test(data.group)||!Number.isSafeInteger(data.groupRevision))throw fail('Invalid attachment group');
          group=await storage.get(`group:${data.group}`);
          if(!group || !group.members.includes(id) || group.revision!==data.groupRevision || data.recipients.some(member=>!group.members.includes(member)))throw fail('Group membership changed; refresh before uploading',409);
        }
        for(const peerId of data.recipients) {
          const peerName=await storage.get(`identity:${peerId}`), peer=peerName?await storage.get(`user:${peerName}`):null;
          if(!peer || peer.blocked.includes(id) || user.blocked.includes(peerId)) throw fail('Recipient unavailable',404);
          if(!peer.capabilities?.includes('files-v1')) throw fail('A recipient needs the LoopChat file update before this attachment can be sent',426);
          if(data.community&&!peer.capabilities?.includes('community-media-v1'))throw fail('A member needs the community media update before this attachment can be sent',426);
          let accepted=group!==null||!!data.community||peer.capabilities?.includes('member-dms-v1')&&await memberContactAllowed(storage,id,peerId,true);
          for(const requestId of user.requests) {const row=await storage.get(`request:${requestId}`);if(row?.status==='accepted' && ((row.from===id && row.to===peerId)||(row.to===id && row.from===peerId))) {accepted=true;break;}}
          if(!accepted) throw fail('Attachments require accepted friendship',403);
        }
        const leases=await storage.get('file-leases')??{};
        for(const [key,lease] of Object.entries(leases)) if(lease.until<=now) delete leases[key];
        const reserved=data.bytes+Math.ceil(data.bytes/65536)*1024;
        const existing=leases[data.id];
        if(existing?.community&&existing.message&&JSON.stringify(existing.recipients)!==JSON.stringify(data.recipients))throw fail('Accepted attachment recipients are immutable',409);
        reservationCreated=!existing;
        if(existing && (existing.owner!==id || existing.bytes!==reserved || JSON.stringify(existing.community??null)!==JSON.stringify(data.community??null) || (existing.group??null)!==(data.group??null))) throw fail('File identifier occupied',409);
        const capacity=Number(this.env.FILE_ACCOUNT_CAPACITY_BYTES??4*1024*1024*1024);
        if(!Number.isSafeInteger(reserved) || reserved<1 || (!existing && (Object.keys(leases).length>=512 || Object.values(leases).reduce((sum,l)=>sum+l.bytes,0)+reserved>capacity))) throw fail('Free host attachment storage is full; retry after space becomes available',507);
        // Reserve before a cross-object operation; failure can only temporarily
        // overcount storage, never admit more than the account budget.
        leases[data.id]??={owner:id,bytes:reserved,until:now+7*86400000,...(data.group?{group:data.group}: {}),...(data.community?{community:data.community}: {})};
        if(data.community&&!leases[data.id].message)leases[data.id].recipients=data.recipients;
        await storage.put({'file-leases':leases,[`file-owner:${data.id}`]:id});
      }
      // File-object I/O runs after the directory input gate is released.
      // Authentication/reservation remains serialized; only cleanup re-enters.
      return {outsideGate:async()=>{
      const result=await this.env.FILES.getByName(data.id).fetch(new Request('https://loopchat.internal/file',{method:'POST',body:JSON.stringify({actor:id,action:path.split('/').at(-1),data,blocked:user.blocked,communityAccess:!!existingLease?.community||!!data.community,cancelUnpublished:!!existingLease?.community&&!existingLease.message})}));
      await reenter(this.ctx,async()=>{
      if(result.status===200&&existingLease?.community&&path.endsWith('/file-get'))await authorizeCommunityFile(this,id,(await storage.get('file-leases')??{})[data.id]??existingLease,'file-get',data);
      if(result.status===200&&path.endsWith('/file-commit')){
        const leases=await storage.get('file-leases')??{};
        if(leases[data.id]?.owner===id){leases[data.id].complete=true;await storage.put('file-leases',leases);}
      }
      if(reservationCreated && path.endsWith('/file-open') && [400,403,404,409,507].includes(result.status)) {
        // Validation/quota failure created no upload. Do not let repeated
        // impossible requests reserve the whole free account for seven days.
        const leases=await storage.get('file-leases')??{};
        if(leases[data.id]?.owner===id) {delete leases[data.id];await storage.put('file-leases',leases);await storage.delete(`file-owner:${data.id}`);}
      }
      if(path.endsWith('/file-cancel') && result.status===200) {
        const leases=await storage.get('file-leases')??{};
        if(leases[data.id]?.owner===id) {delete leases[data.id];await storage.put('file-leases',leases);await storage.delete(`file-owner:${data.id}`);}
      }

      });return result;}};
    }
    if (path.endsWith('/background-token')) {
      if(data.channel!==undefined && data.channel!=='foreground')throw fail('Invalid background channel');
      if(data.callAlerts!==undefined&&(typeof data.callAlerts!=='boolean'||data.channel==='foreground'))throw fail('Invalid call-alert registration');
      if(data.delivery!==undefined&&(data.delivery!=='sealed-v1'||data.channel!=='foreground'))throw fail('Encrypted streaming requires a foreground session');
      if (data.token !== null && (typeof data.token !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(data.token))) throw fail('Invalid background registration');
      const foreground=data.channel==='foreground',key=`${foreground?'foreground':'background'}:${id}`;
      if (data.token === null) await storage.delete(key);
      else await storage.put(key,{hash:createHash('sha256').update(data.token).digest('hex'),until:now+90*86400000,...(foreground&&data.delivery==='sealed-v1'?{delivery:'sealed-v1'}:{}),...(data.callAlerts===true?{callAlerts:true}:{})});
      for (const socket of this.ctx.getWebSockets?.(`${foreground?'event':'alert'}:${id}`) ?? []) socket.close(1000,'Registration changed');
      return json({ok:true});
    }
    if (path.endsWith('/mail-send')) {
      if (!idPattern.test(data.peer ?? '') || !/^[A-Za-z0-9_-]{24}$/.test(data.id ?? '') ||
          (data.kind !== undefined && data.kind !== 'media') ||
          (data.retain !== undefined && typeof data.retain !== 'boolean') ||
          (data.here !== undefined && (typeof data.here !== 'boolean' || data.group === undefined)) ||
          (data.chat!==undefined && data.chat!==id && !/^[A-Za-z0-9_-]{24}$/.test(data.chat)) ||
          typeof data.envelope !== 'string' || data.envelope.length > 49152 ||
          !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(data.envelope) ||
          typeof data.alert !== 'boolean') throw fail('Invalid encrypted message');
      const peerName = await storage.get(`identity:${data.peer}`);
      const peer = peerName ? await storage.get(`user:${peerName}`) : null;
      if (!peer || peer.blocked.includes(id) || user.blocked.includes(peer.id)) throw fail('User unavailable',404);
      let accepted = peer.capabilities?.includes('member-dms-v1') && await memberContactAllowed(storage,id,peer.id,true);
      if(data.group!==undefined) {
        if(!/^[A-Za-z0-9_-]{24}$/.test(data.group)||!Number.isSafeInteger(data.groupRevision))throw fail('Invalid group routing');
        const group=await storage.get(`group:${data.group}`);
        if(!group || !group.members.includes(id) || !group.members.includes(peer.id))throw fail('Group membership changed; refresh before sending',409);
        if(group.revision!==data.groupRevision){
          // Complete a previously admitted media header after an unrelated
          // member/role change; removed members still fail the check above.
          const root=data.kind==='media' && /^[A-Za-z0-9_-]{24}$/.test(data.mediaRoot??'') ? await storage.get(`mail:${peer.id}:${data.mediaRoot}`)??await storage.get(`mail-history:${peer.id}:${data.mediaRoot}`):null;
          if(root?.from!==id || root.group!==data.group || root.groupRevision!==data.groupRevision)throw fail('Group membership changed; refresh before sending',409);
        }
        accepted=true;
      }
      if(data.receiptFor!==undefined) {
        if(!/^[A-Za-z0-9_-]{24}$/.test(data.receiptFor))throw fail('Invalid receipt routing');
        const original=await storage.get(`mail:${id}:${data.receiptFor}`)??await storage.get(`mail-history:${id}:${data.receiptFor}`);
        if(original?.from===peer.id)accepted=true;
      }
      for (const requestId of user.requests) {
        const row = await storage.get(`request:${requestId}`);
        if (row?.status === 'accepted' && ((row.from === id && row.to === peer.id) ||
            (row.to === id && row.from === peer.id))) { accepted = true; break; }
      }
      if (!accepted) throw fail('Encrypted mail requires accepted friendship',403);
      const key = `mail:${peer.id}:${data.id}`;
      const history = await storage.get(`mail-history:${peer.id}:${data.id}`);
      if (history?.until > now) {
        if (history.from !== id || (history.hash !== createHash('sha256').update(data.envelope).digest('hex') && !(history.kind === 'media' && data.kind === 'media'))) throw fail('Message identifier occupied',409);
        return json({ok:true,receivedAt:history.receivedAt,sequence:history.sequence});
      }
      const previous = await storage.get(key);
      if (previous) {
        if (previous.from !== id || previous.envelope !== data.envelope) throw fail('Message identifier occupied',409);
        const oldExpiry = this.expiryKey(peer.id,previous);
        previous.until=now+7*86400000;
        if(data.retain===true && data.kind!=='media') previous.retained=true;
        await storage.transaction(async tx => {
          await tx.delete(oldExpiry);
          await tx.put({[key]:previous,[this.expiryKey(peer.id,previous)]:true});
        });
        await this.scheduleExpiry(previous.until);
        return json({ok:true,...(previous.receivedAt ? {receivedAt:previous.receivedAt,sequence:previous.sequence} : {})});
      }
      const stats = {normal:0,media:0,bytes:0};
      const index = await this.mailIndex(peer.id, now, stats);
      if (data.kind === 'media' ? stats.media >= 256 || stats.bytes + data.envelope.length > 8*1024*1024 : stats.normal >= 2048) {
        throw fail('Recipient encrypted inbox full; retry later',429);
      }
      const sequence = (await storage.get(`mail-sequence:${peer.id}`) ?? 0) + 1;
      const row = {id:data.id, from:id, envelope:data.envelope, alert:data.alert, receivedAt:now, sequence, until:now+7*86400000,
        ...(data.here===true?{here:(this.ctx.getWebSockets?.(`event:${peer.id}`)??[]).some(ws=>ws.readyState===1)}:{}),
        ...(data.group?{group:data.group,groupRevision:data.groupRevision}:{}),
        ...(data.chat!==undefined?{chat:data.chat}:{}),
        ...(data.retain===true && data.kind!=='media' ? {retained:true} : {}),
        ...(data.kind === 'media' ? {kind:'media'} : {})};
      await storage.transaction(async tx => {
        await tx.put({[key]:row, [`mail-index:${peer.id}`]:[...index,data.id],
          [`mail-sequence:${peer.id}`]:sequence, [this.expiryKey(peer.id,row)]:true});
      });
      await this.scheduleExpiry(row.until);
      // Only after the transaction commits. The receiver must still verify the
      // sender's JWS/JWE and save locally before issuing its signed receipt.
      foregroundMail(this,peer.id,row);
      if (data.alert) {
        for (const socket of this.ctx.getWebSockets?.(`alert:${peer.id}`) ?? []) {
          try { socket.send(JSON.stringify({account:peer.id,chat:data.chat??id,id:data.id,actor:id})); } catch { socket.close(); }
        }
        const registration = await storage.get(`push:${peer.id}`);
        if (registration?.until > now && this.push.secret) {
          const rateKey = `push-rate:${id}:${peer.id}`, last = await storage.get(rateKey) ?? 0;
          if (now-last >= 20000) {
            await storage.put(rateKey,now);
            this.ctx.waitUntil(this.push.send(registration.token,peer.id,data.chat??id,id,pushOptions(registration)).catch(()=>{}));
          }
        }
      }
      return json({ok:true,receivedAt:row.receivedAt,sequence:row.sequence});
    }
    if (path.endsWith('/mail-fetch')) {
      if (data.media !== undefined && typeof data.media !== 'boolean') throw fail('Invalid mailbox kind');
      if(data.batch!==undefined && (!Number.isInteger(data.batch)||data.batch<1||data.batch>8))throw fail('Invalid inbox batch');
      const index = await this.mailIndex(id, now), rows = [];
      for (const packet of index) {
        const row = await storage.get(`mail:${id}:${packet}`);
        if(user.blocked.includes(row.from))continue;
        if(row.group){const group=await storage.get(`group:${row.group}`);if(!group || group.deleted || !group.members.includes(id))continue;}
        if (data.media === true ? row.kind === 'media' : row.kind !== 'media') rows.push(row);
        if (rows.length === (data.batch??2)) break;
      }
      return json({messages:rows,mediaQueue:1});
    }
    if (path.endsWith('/mail-ack')) {
      if (!Array.isArray(data.ids) || data.ids.length > 32 || data.ids.some(value =>
          typeof value !== 'string' || !/^[A-Za-z0-9_-]{24}$/.test(value))) throw fail('Invalid mailbox acknowledgement');
      const index = await this.mailIndex(id,now);
      for (const packet of data.ids) {
        const row=await storage.get(`mail:${id}:${packet}`);
        if (!row) continue;
        const history = {id:packet,from:row.from,hash:createHash('sha256').update(row.envelope).digest('hex'),
          ...(row.group?{group:row.group,groupRevision:row.groupRevision}:{}),
          receivedAt:row.receivedAt,sequence:row.sequence,until:now+7*86400000,...(row.kind === 'media' ? {kind:'media'} : {})};
        const previousHistory = await storage.get(`mail-history-index:${id}`) ?? [];
        const nextHistory = [...previousHistory.filter(value=>value!==packet),packet];
        await storage.transaction(async tx => {
          await tx.delete(this.expiryKey(id,row));
          await tx.delete(`mail:${id}:${packet}`);
          if (nextHistory.length > 512) {
            const removed=nextHistory.shift(), old=await tx.get(`mail-history:${id}:${removed}`);
            if(old) await tx.delete(this.expiryKey(id,old));
            await tx.delete(`mail-history:${id}:${removed}`);
          }
          await tx.put({[`mail-history:${id}:${packet}`]:history,[`mail-history-index:${id}`]:nextHistory,
            [this.expiryKey(id,history)]:true});
        });
        await this.scheduleExpiry(history.until);
      }
      await storage.put(`mail-index:${id}`, index.filter(value=>!data.ids.includes(value)));
      return json({ok:true});
    }
    if (path.endsWith('/push-token')) {
      if(data.platform!==undefined&&!['android','apple'].includes(data.platform))throw fail('Invalid notification platform');
      if(data.platform!=='apple'&&data.preferences!==undefined&&(!data.preferences||Array.isArray(data.preferences)||Object.keys(data.preferences).length!==1||typeof data.preferences.callAlerts!=='boolean'))throw fail('Invalid call-alert preferences');
      const preferences=data.platform==='apple'&&data.token!==null?applePushPreferences(data.preferences):null;
      if (data.token !== null && (typeof data.token !== 'string' || !/^[A-Za-z0-9:_-]{20,4096}$/.test(data.token))) throw fail('Invalid notification registration');
      if (!this.push.secret && data.token !== null) throw fail('Closed-app notifications are not configured yet',503);
      if (data.token === null) await storage.delete(`push:${id}`);
      else await storage.put(`push:${id}`, { token:data.token, until:now+30*86400000,...(data.platform==='apple'?{platform:'apple',preferences}:data.preferences?.callAlerts===true?{callAlerts:true}:{}) });
      return json({ok:true});
    }
    if (path.endsWith('/notify')) {
      if (!idPattern.test(data.peer ?? '')) throw fail('Invalid notification recipient');
      const name=await storage.get(`identity:${data.peer}`), target=name ? await storage.get(`user:${name}`) : null;
      if (!target || user.blocked.includes(target.id) || target.blocked.includes(id)) throw fail('User unavailable',404);
      let allowed=false;
      for (const requestId of user.requests) {
        const row=await storage.get(`request:${requestId}`);
        if (row?.status==='accepted' && ((row.from===id && row.to===target.id)||(row.to===id && row.from===target.id))) { allowed=true; break; }
      }
      if (!allowed) throw fail('Notification requires accepted friendship',403);
      const key=`push-rate:${id}:${target.id}`, last=await storage.get(key) ?? 0;
      if (now-last<20000) return json({queued:false});
      const registration=await storage.get(`push:${target.id}`);
      if (!registration || registration.until<now || !this.push.secret) return json({queued:false});
      await storage.put(key,now);
      // Do not hold the directory lock during Google requests or slow text.
      this.ctx.waitUntil(this.push.send(registration.token,target.id,id,undefined,pushOptions(registration)).catch(()=>{}));
      return json({queued:true});
    }
    const proof = { certificate:body.certificate, nonce:body.nonce, payload:body.payload, signature:body.signature };
    if (path.endsWith('/resolve')) {
      if (typeof data.username !== 'string' || !username.test(data.username)) throw fail('Invalid username');
      const target = await storage.get(`user:${data.username}`);
      if (!target || target.id === id || user.blocked.includes(target.id) || target.blocked.includes(id)) throw fail('User unavailable',404);
      return json({ username:target.username, identity:target.id });
    }
    if (path.endsWith('/unregister')) {
      await storage.transaction(tx=>this.removeUser(user,tx));
      await this.media.removeAccount(id);
      await this.scheduleExpiry(Date.now()+1000);
      return json({ ok:true });
    }
    if (path.endsWith('/request')) {
      const name = canonicalHandle(data.username,{allowReserved:owned===data.username});
      if (typeof name !== 'string' || !username.test(name)) throw fail('Invalid username');
      const target = await storage.get(`user:${name}`);
      if (!target || target.id === id) throw fail('User unavailable', 404);
      if (user.blocked.includes(target.id) || target.blocked.includes(id)) throw fail('User unavailable', 404);
      if (data.identity !== target.id || data.fromUsername !== user.username || typeof data.id !== 'string' || !/^[A-Za-z0-9_-]{24}$/.test(data.id)) throw fail('Friend identity changed. Send a new request.');
      for (const requestId of user.requests) {
        const previous = await storage.get(`request:${requestId}`);
        if (previous && ((previous.from === id && previous.to === target.id) || (previous.to === id && previous.from === target.id))) return json({ status: previous.status });
      }
      if (user.requests.length >= 32 || target.requests.length >= 32) throw fail('Friend request limit reached', 429);
      if (await storage.get(`request:${data.id}`)) throw fail('Request identifier occupied',409);
      const row = { id: data.id, from: id, to: target.id, status: 'pending', room: token(), key: token(), created: now, requestProof:proof };
      user.requests.push(row.id); target.requests.push(row.id);
      await storage.put({ [`request:${row.id}`]: row, [`user:${user.username}`]: user, [`user:${target.username}`]: target });
      return json({ status: 'pending' });
    }
    if(path.endsWith('/cancel-request')) {
      if(Object.keys(data).length!==1 || !/^[A-Za-z0-9_-]{24}$/.test(data.id??''))throw fail('Invalid request');
      const row=await storage.get(`request:${data.id}`);
      if(!row)return json({ok:true});
      if(row.from!==id || row.status!=='pending')throw fail('Only an outgoing pending request can be canceled',403);
      const name=await storage.get(`identity:${row.to}`),peer=name?await storage.get(`user:${name}`):null;
      await storage.transaction(async tx=>{user.requests=user.requests.filter(r=>r!==row.id);await tx.put(`user:${user.username}`,user);if(peer){peer.requests=peer.requests.filter(r=>r!==row.id);await tx.put(`user:${name}`,peer);}await tx.delete(`request:${row.id}`);});
      return json({ok:true});
    }
    if (path.endsWith('/decide')) {
      if (!['accept', 'decline', 'block'].includes(data.decision) || typeof data.id !== 'string' || !/^[A-Za-z0-9_-]{24}$/.test(data.id)) throw fail('Invalid decision');
      const row = await storage.get(`request:${data.id}`);
      if (!row || row.to !== id || row.status !== 'pending') throw fail('Request unavailable', 404);
      if (data.decision === 'accept') {
        if (data.from !== row.from || data.to !== id) throw fail('Friend identity changed');
        // Accepted relationships already share the bounded 32-entry request
        // index. The old eight-friend test cap made a 15-person group impossible
        // to create normally, despite its separate authenticated roster limit.
        row.status = 'accepted'; row.acceptProof=proof; await storage.put(`request:${row.id}`, row);
      }
      else {
        const fromName = await storage.get(`identity:${row.from}`), sender = await storage.get(`user:${fromName}`);
        user.requests = user.requests.filter(r => r !== row.id);
        sender.requests = sender.requests.filter(r => r !== row.id);
        if (data.decision === 'block' && !user.blocked.includes(row.from)) { if (user.blocked.length >= 256) throw fail('Block limit reached'); user.blocked.push(row.from); }
        await storage.put({ [`user:${user.username}`]: user, [`user:${sender.username}`]: sender }); await storage.delete(`request:${row.id}`);
      }
      return json({ ok: true });
    }
    const rows = [];
    for (const requestId of user.requests) {
      const row = await storage.get(`request:${requestId}`); if (!row) continue;
      const peerId = row.from === id ? row.to : row.from;
      const name = await storage.get(`identity:${peerId}`), peer = await storage.get(`user:${name}`);
      if (!peer || peer.blocked.includes(id) || user.blocked.includes(peerId)) continue;
      rows.push({ id: row.id, incoming: row.to === id, username: peer.username, identity: peerId, status: row.status,
        requestProof:row.requestProof,
        ...(peer.capabilityProof?{capabilityProof:peer.capabilityProof}:{}),
        ...(row.status === 'accepted' ? { room: row.room, key: row.key, host: row.from === id, acceptProof:row.acceptProof } : {}) });
    }
    return json({ username: user.username, requests: rows, blocked:user.blocked });
  }

  async removeUser(user, storage = this.ctx.storage) {
    const id = user.id;
    await removeCommunityAccount(storage,id);
    for(const key of [`media-preferences:${id}`,`media-recent:${id}`,`media-rate:${id}`])await storage.delete(key);
    await storage.delete(`logout:${id}`);
    if(user.displayKey)await storage.delete(`display:${user.displayKey}`);
    await clearMemberContacts(storage,id);
    await clearProfiles(storage,id);
    await clearBanners(storage,id);
    await clearAccount(storage,id);
    const groups=await storage.get(`owned-groups:${id}`)??[];
    for(const group of groups)await storage.delete(`group:${group}`);
    await storage.delete(`owned-groups:${id}`);
    if(groups.length)await storage.put('groupCount',Math.max(0,(await storage.get('groupCount')??groups.length)-groups.length));
    await storage.delete(`background:${id}`);
    await storage.delete(`foreground:${id}`);
    for (const socket of this.ctx.getWebSockets?.(`alert:${id}`) ?? []) socket.close(1000,'Account removed');
    for (const socket of this.ctx.getWebSockets?.(`event:${id}`) ?? []) socket.close(1000,'Account removed');
    const incoming = await storage.get(`mail-index:${id}`) ?? [];
    for (const packet of incoming) {
      const row=await storage.get(`mail:${id}:${packet}`);
      if (row) await storage.delete(this.expiryKey(id,row));
      await storage.delete(`mail:${id}:${packet}`);
    }
    await storage.delete(`mail-index:${id}`);
    for (const packet of await storage.get(`mail-history-index:${id}`) ?? []) {
      const row = await storage.get(`mail-history:${id}:${packet}`);
      if (row) await storage.delete(this.expiryKey(id,row));
      await storage.delete(`mail-history:${id}:${packet}`);
    }
    await storage.delete(`mail-history-index:${id}`);
    await storage.delete(`mail-sequence:${id}`);
    await storage.delete(`push:${id}`);
    for (const requestId of user.requests) {
      const row = await storage.get(`request:${requestId}`); if (!row) continue;
      const peerId = row.from === id ? row.to : row.from, peerName = await storage.get(`identity:${peerId}`);
      const peer = peerName ? await storage.get(`user:${peerName}`) : null;
      const packets = await storage.get(`mail-index:${peerId}`) ?? [], kept = [];
      for (const packet of packets) {
        const message = await storage.get(`mail:${peerId}:${packet}`);
        if (message?.from === id) {
          await storage.delete(this.expiryKey(peerId,message));
          await storage.delete(`mail:${peerId}:${packet}`);
        }
        else kept.push(packet);
      }
      await storage.put(`mail-index:${peerId}`,kept);
      if (peer) { peer.requests = peer.requests.filter(r => r !== requestId); await storage.put(`user:${peerName}`,peer); }
      await storage.delete(`request:${requestId}`);
    }
    await storage.delete(`user:${user.username}`); await storage.delete(`identity:${id}`);
    await storage.put('userCount',Math.max(0,(await storage.get('userCount') ?? 1)-1));
  }
  async mailIndex(id, now, stats) {
    const index = await this.ctx.storage.get(`mail-index:${id}`) ?? [], kept = [];
    for (const packet of index) {
      const row = await this.ctx.storage.get(`mail:${id}:${packet}`);
      if (row && (row.retained || row.until > now)) {
        kept.push(packet);
        if (stats) { if (row.kind === 'media') { stats.media++; stats.bytes += row.envelope.length; } else stats.normal++; }
      }
      else {
        if (row) await this.ctx.storage.delete(this.expiryKey(id,row));
        await this.ctx.storage.delete(`mail:${id}:${packet}`);
      }
    }
    if (kept.length !== index.length) await this.ctx.storage.put(`mail-index:${id}`,kept);
    return kept;
  }
  async alertConnection(request,id,foreground=false) {
    const bearer=request.headers.get('Authorization')?.replace(/^Bearer /,'');
    if (request.method !== 'GET' || request.headers.get('Upgrade')?.toLowerCase() !== 'websocket' ||
        typeof bearer !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(bearer)) throw fail('Invalid alert request',401);
    const registration=await this.ctx.storage.get(`${foreground?'foreground':'background'}:${id}`);
    if (!registration || registration.until < Date.now() ||
        registration.hash !== createHash('sha256').update(bearer).digest('hex')) throw fail('Background registration expired',401);
    const tag=`${foreground?'event':'alert'}:${id}`;
    const existing=this.ctx.getWebSockets(tag).filter(ws=>ws.readyState===1);
    if (existing.length >= 2) throw fail('Background connection limit',429);
    const [client,server]=Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server,[tag]);
    const streaming=foreground&&registration.delivery==='sealed-v1';
    server.serializeAttachment({account:id,...(!foreground&&registration.callAlerts===true?{callAlerts:true}:{}),...(streaming?{delivery:'sealed-v1',registration:registration.hash,
      origin:new URL(request.url).origin,ip:request.headers.get('CF-Connecting-IP')??'local'}:{})});
    if(foreground) {
      server.send(JSON.stringify({account:id,...(streaming?{rpc:'signed-v1',nextNonce:this.nextChallenge(id,true)}:{})}));
      return new Response(null,{status:101,webSocket:client});
    }
    for (const packet of await this.mailIndex(id,Date.now())) {
      const row=await this.ctx.storage.get(`mail:${id}:${packet}`);
      if (row?.alert) server.send(JSON.stringify({account:id,chat:row.chat??row.from,id:row.id,actor:row.from}));
    }
    return new Response(null,{status:101,webSocket:client});
  }
  expiryKey(id,row) { return `mail-expiry:${String(row.until).padStart(13,'0')}:${id}:${row.id}`; }
  async scheduleExpiry(until) {
    const alarm=await this.ctx.storage.getAlarm();
    if (alarm===null || alarm>until) await this.ctx.storage.setAlarm(until);
  }
  async alarm() {
    await this.ctx.blockConcurrencyWhile(async()=>{
      const storage=this.ctx.storage, now=Date.now();
      await this.media.reconcile();
      const moreCommunityGarbage=await collectCommunityGarbage(storage);
      const nextExpressions=await collectServerExpressions(storage,now);
      const nextEvent=await communityEventReminders(this,now);
      const expired=await storage.list({prefix:'mail-expiry:',end:`mail-expiry:${String(now+1).padStart(13,'0')}:`,limit:128});
      for (const [key] of expired) {
        const [, ,id,packet]=key.split(':');
        const row=await storage.get(`mail:${id}:${packet}`);
        if (row && !row.retained && row.until<=now) {
          await storage.delete(`mail:${id}:${packet}`);
          const index=await storage.get(`mail-index:${id}`) ?? [];
          await storage.put(`mail-index:${id}`,index.filter(value=>value!==packet));
        }
        const history = await storage.get(`mail-history:${id}:${packet}`);
        if (history?.until <= now) await storage.delete(`mail-history:${id}:${packet}`);
        await storage.delete(key);
      }
      const next=await storage.list({prefix:'mail-expiry:',limit:1});
      const nextMail=next.size?Number(next.keys().next().value.split(':')[1]):Infinity;
      const nextMedia=await this.media.nextExpiry();
      const nextCommunity=moreCommunityGarbage?now+1000:Infinity;
      if(Number.isFinite(Math.min(nextMail,nextMedia,nextCommunity,nextEvent,nextExpressions)))await storage.setAlarm(Math.max(now+1000,Math.min(nextMail,nextMedia,nextCommunity,nextEvent,nextExpressions)));
    });
    await this.media.drain();
  }
  async webSocketMessage(ws,message) { await mailRpc(this,ws,message); }
  webSocketClose() {}
  webSocketError(ws) { try { ws.close(1011,'Alert disconnected'); } catch {} }
}
