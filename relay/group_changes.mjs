// Signed, bounded transitions extend the existing owner-signed group roster.
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const member=/^[a-f0-9]{64}$/;
export function transition(group, actor, data) {
  if(!group || group.deleted || !group.members?.includes(actor)) throw fail('Group unavailable',403);
  if(data.id!==group.id || data.revision!==group.revision+1) throw fail('Group changed; refresh and retry',409);
  if(data.action==='ban')throw fail('Group chats support kicking only. Use a server for bans and timeouts.',400);
  const allowed=['remove','ban','unban','promote','demote','transfer','leave','delete'];
  if(Object.keys(data).some(k=>!['id','revision','action','member'].includes(k)) || !allowed.includes(data.action))throw fail('Invalid group action');
  const owner=actor===group.owner, admin=group.admins.includes(actor), target=data.member;
  const next={...group,members:[...group.members],admins:[...group.admins],banned:[...(group.banned??[])],revision:data.revision};
  if(data.action==='leave') {
    if(target!==undefined && target!==actor)throw fail('You can only leave for yourself',403);
    if(owner)throw fail('Transfer ownership or delete the group before leaving',403);
    next.members=next.members.filter(m=>m!==actor);next.admins=next.admins.filter(m=>m!==actor);
  } else if(data.action==='delete') {
    if(!owner)throw fail('Only the owner can delete the group',403);
    next.deleted=true;next.members=[];next.admins=[];
  } else {
    if(!member.test(target??'') || target===group.owner)throw fail('The owner cannot be changed by this action',403);
    if(['remove','ban'].includes(data.action)) {
      if(!owner && (!admin || group.admins.includes(target)))throw fail('Only owners or authorized admins can remove this member',403);
      if(!next.members.includes(target))throw fail('Choose a current member',404);
      next.members=next.members.filter(m=>m!==target);next.admins=next.admins.filter(m=>m!==target);
      if(data.action==='ban'&&!next.banned.includes(target))next.banned.push(target);
    } else {
      if(!owner)throw fail('Only the owner can manage roles, bans and ownership',403);
      if(data.action==='unban')next.banned=next.banned.filter(m=>m!==target);
      else {
        if(!next.members.includes(target))throw fail('Choose a current member',404);
        if(data.action==='promote'&&!next.admins.includes(target))next.admins.push(target);
        if(data.action==='demote')next.admins=next.admins.filter(m=>m!==target);
        if(data.action==='transfer'){next.owner=target;next.admins=next.admins.filter(m=>m!==target);}
      }
    }
  }
  if(next.banned.length>256)throw fail('Group ban list is full',429);
  return next;
}
export async function changeGroup(service,user,data,proof) {
  const storage=service.ctx.storage, current=await storage.get(`group:${data.id}`);
  // Exact retries return the same signed transition after a lost acknowledgement.
  if(current?.deleted && current.lastActor===user.id && current.lastPayload===proof.payload)return {ok:true};
  if(current?.lastChange && current.lastActor===user.id && current.lastChange.payload===proof.payload)return {proof:current.proof};
  const next=transition(current,user.id,data), previous=current.proof;
  if(data.action!=='delete' && current?.members)for(const id of current.members) {
    const name=await storage.get(`identity:${id}`), peer=name?await storage.get(`user:${name}`):null;
    if(!peer && await storage.get(`deleted:${id}`))continue;
    if(!peer?.capabilities?.includes('groups-v2'))throw fail('All members need V0.25.5 for group administration',426);
  }
  const root=previous.root??previous, changes=[...(previous.changes??[]),proof];
  if(changes.length>16)throw fail('The owner must connect to checkpoint group permissions before more changes',409);
  next.proof={root,changes};next.lastChange=proof;next.lastActor=user.id;
  await storage.transaction(async tx=>{
    await tx.put(`group:${data.id}`,next.deleted?{id:next.id,owner:next.owner,revision:next.revision,deleted:true,lastActor:user.id,lastPayload:proof.payload}:next);
    if(next.deleted){
      const owned=await tx.get(`owned-groups:${current.owner}`)??[];
      await tx.put({[`owned-groups:${current.owner}`]:owned.filter(id=>id!==data.id),groupCount:Math.max(0,(await tx.get('groupCount')??1)-1)});
    }
    if(next.owner!==current.owner) {
      const old=await tx.get(`owned-groups:${current.owner}`)??[], owned=await tx.get(`owned-groups:${next.owner}`)??[];
      if(owned.length>=32)throw fail('New owner group capacity reached',429);
      await tx.put({[`owned-groups:${current.owner}`]:old.filter(id=>id!==data.id),[`owned-groups:${next.owner}`]:[...new Set([...owned,data.id])]});
    }
  });
  return {proof:next.proof};
}
