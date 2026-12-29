const fail=(message,status=400)=>Object.assign(new Error(message),{status});
export function resolveMentions(data,server,channel,actor,roster,permissions,online) {
  if(data===undefined)return [];
  if(!data||Object.keys(data).length!==4||!Array.isArray(data.users)||!Array.isArray(data.roles)||typeof data.everyone!=='boolean'||typeof data.here!=='boolean'||Object.keys(data).some(k=>!['users','roles','everyone','here'].includes(k))||new Set(data.users).size!==data.users.length||new Set(data.roles).size!==data.roles.length)throw fail('Invalid mentions');
  if(data.users.length+data.roles.length+Number(data.everyone)+Number(data.here)>(server.safety?.mentions??10))throw fail('Too many mentions',429);
  if(data.users.some(id=>! /^[a-f0-9]{64}$/.test(id)||!roster[id]))throw fail('Mentioned member is not available in this channel',403);
  const canBroadcast=permissions.has('mentionEveryone');
  if((data.everyone||data.here)&&!canBroadcast)throw fail('You cannot mention everyone in this channel',403);
  for(const id of data.roles)if(! /^[A-Za-z0-9_-]{24}$/.test(id)||!server.roles[id]||!server.roles[id].mentionable&&!canBroadcast)throw fail('This role cannot be mentioned',403);
  const result=new Set(data.users);
  for(const id of Object.keys(roster)) {
    if(data.everyone||data.here&&online(id)||server.members[id].roles.some(role=>data.roles.includes(role)))result.add(id);
  }
  result.delete(actor);
  return [...result].sort();
}
