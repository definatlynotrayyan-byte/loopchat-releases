import {effectiveCommunityPermissions} from './communities.mjs';

const token=/^[A-Za-z0-9_-]{24}$/;
const fail=(message,status=403)=>Object.assign(new Error(message),{status});

// The file objects are private internal bindings. Every public request passes
// this current membership check, including after an awaited file-object read.
export async function authorizeCommunityFile(directory,actor,lease,action,data={}){
  const storage=directory.ctx.storage,scope=lease.community;
  if(lease.cancelled&&action!=='file-cancel')throw fail('Attachment was cancelled',410);
  if(!scope||!token.test(scope.server??'')||!token.test(scope.channel??''))throw fail('Invalid community attachment',400);
  const server=await storage.get(`community:${scope.server}`),channel=server?.channels[scope.channel];
  if(!server||!channel||channel.deleted||await storage.get(`community-channel-owner:${scope.channel}`)!==scope.server)throw fail('Community attachment unavailable');
  const permissions=effectiveCommunityPermissions(server,actor,channel);
  if(!permissions.has('view')||!permissions.has('history'))throw fail('Community attachment access was revoked');
  if(action==='file-get'){
    if(actor!==lease.owner){
      const message=lease.message?await storage.get(`community-message:${scope.channel}:${lease.message}`):null;
      if(!message||message.server!==scope.server||message.attachment!==data.id||message.deletedAt||!message.recipients.includes(actor))throw fail('Attachment is not available to this member');
    }
  }else{
    if(actor!==lease.owner)throw fail('File owner required');
    if(action!=='file-cancel'&&(!permissions.has('send')||!permissions.has('upload')||scope.voice&&!permissions.has('voiceMessage')))throw fail('You cannot upload in this channel');
  }
  if(action==='file-open'){
    if(data.group!==undefined||Object.keys(scope).some(k=>!['server','channel','voice'].includes(k))||scope.voice!==undefined&&typeof scope.voice!=='boolean')throw fail('Invalid attachment scope',400);
    if(!['text','announcement'].includes(channel.type))throw fail('This channel does not accept attachments',400);
    for(const recipient of data.recipients??[]){
      const p=effectiveCommunityPermissions(server,recipient,channel);
      if(!p.has('view')||!p.has('history'))throw fail('Channel membership changed; refresh before uploading',409);
    }
  }
  return scope;
}
