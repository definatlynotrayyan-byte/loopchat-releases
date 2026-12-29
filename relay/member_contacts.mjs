// A shared group/server can introduce two identities without pretending that
// they accepted a friendship. Only certificates and routing metadata live here;
// profiles, attachments and messages retain their existing client encryption.
const identity=/^[a-f0-9]{64}$/, token=/^[A-Za-z0-9_-]{24}$/;
const pair=(a,b)=>`member-contact:${[a,b].sort().join(':')}`;
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
async function person(storage,id){const name=await storage.get(`identity:${id}`);return name?await storage.get(`user:${name}`):null;}
export async function memberContactAllowed(storage,a,b,dm=false){
  const row=await storage.get(pair(a,b));return !!row&&(!dm||row.dm===true);
}
function wake(service,ids){for(const id of ids)for(const ws of service.ctx.getWebSockets?.(`event:${id}`)??[])try{ws.send(JSON.stringify({account:id}));}catch{}}
async function listing(storage,user){
  const contacts=[];
  for(const id of await storage.get(`member-contact-index:${user.id}`)??[]){
    const peer=await person(storage,id),row=await storage.get(pair(user.id,id));
    if(!row||!peer||user.blocked.includes(id)||peer.blocked.includes(user.id))continue;
    contacts.push({identity:id,username:peer.username,name:peer.displayName??peer.username,
      certificate:peer.certificate,proof:peer.capabilityProof??null,dm:row.dm===true});
  }
  return {contacts,version:await storage.get(`member-contact-version:${user.id}`)??0};
}
export async function memberContactRequest(service,user,data,action){
  const storage=service.ctx.storage;
  if(action==='member-sync'){
    if(Object.keys(data).length)throw fail('Invalid member sync');
    return listing(storage,user);
  }
  if(Object.keys(data).some(k=>!['peer','group','server','message'].includes(k))||
      !identity.test(data.peer??'')||data.peer===user.id||typeof data.message!=='boolean'||
      (!!data.group===!!data.server)||!token.test(data.group??data.server??''))throw fail('Invalid member contact');
  const peer=await person(storage,data.peer);
  if(!peer||user.blocked.includes(peer.id)||peer.blocked.includes(user.id))throw fail('Member unavailable',404);
  if(data.group){
    const group=await storage.get(`group:${data.group}`);
    if(!group||group.deleted||!group.members.includes(user.id)||!group.members.includes(peer.id))throw fail('You no longer share this group',403);
  }else{
    const server=await storage.get(`community:${data.server}`);
    if(!server||server.deleted||server.banned.includes(user.id)||server.banned.includes(peer.id)||
        !server.members[user.id]||!server.members[peer.id]||server.integrations?.[peer.id])throw fail('You no longer share this server',403);
  }
  if(data.message&&!peer.capabilities?.includes('member-dms-v1'))throw fail('This member needs the messaging update. Ask them to Check for updates in LoopChat.',426);
  const k=pair(user.id,peer.id);
  await storage.transaction(async tx=>{
    for(const [actor,target] of [[user.id,peer.id],[peer.id,user.id]]){
      const index=await tx.get(`member-contact-index:${actor}`)??[];
      if(!index.includes(target)){
        if(index.length>=128)throw fail('Member contact capacity reached',429);
        await tx.put(`member-contact-index:${actor}`,[...index,target]);
      }
    }
    const old=await tx.get(k);
    await tx.put(k,{dm:old?.dm===true||data.message,created:old?.created??Date.now()});
    if(!old||(!old.dm&&data.message))for(const actor of [user.id,peer.id])await tx.put(`member-contact-version:${actor}`,(await tx.get(`member-contact-version:${actor}`)??0)+1);
  });
  wake(service,[user.id,peer.id]);return listing(storage,user);
}
export async function clearMemberContacts(storage,id){
  for(const peer of await storage.get(`member-contact-index:${id}`)??[]){
    await storage.delete(pair(id,peer));
    await storage.put(`member-contact-index:${peer}`,(await storage.get(`member-contact-index:${peer}`)??[]).filter(x=>x!==id));
    await storage.put(`member-contact-version:${peer}`,(await storage.get(`member-contact-version:${peer}`)??0)+1);
  }
  await storage.delete(`member-contact-index:${id}`);
  await storage.delete(`member-contact-version:${id}`);
}
