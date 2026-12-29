// Public projections are rebuilt from current metadata on every request. No
// channel, roster, invite, encryption manifest or private cache is indexed.
export const discoveryCategories=['gaming','development','art','study','friends','other'];
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
export function discoveryMetadata(data,current={}) {
  const publicValue=data.public??current.public??false;
  if(typeof publicValue!=='boolean'||data.discoverable!==undefined&&typeof data.discoverable!=='boolean')throw fail('Choose server visibility');
  const discoverable=publicValue&&(data.discoverable??current.discoverable??current.public??false);
  const category=data.category??current.category??'other',tags=data.tags??current.tags??[];
  if(!discoveryCategories.includes(category)||!Array.isArray(tags)||tags.length>8||new Set(tags).size!==tags.length||tags.some(t=>typeof t!=='string'||!t.trim()||t.length>24||/[\u0000-\u001f\u007f]/.test(t)))throw fail('Choose a category and up to 8 short tags');
  return {public:publicValue,discoverable,category,tags:tags.map(t=>t.trim())};
}
export async function serverDiscovery(directory,user,data,person) {
  const storage=directory.ctx.storage,actor=user.id;
  if(!['discover','discovery-hide','discovery-report','discovery-reports'].includes(data.op))return null;
  const listed=s=>s&&!s.deleted&&s.public&&(s.discoverable??true)&&!s.banned.includes(actor);
  const allowed={discover:['query','category','sort','offset'],'discovery-hide':['server','hidden'],'discovery-report':['server','reason'],'discovery-reports':['server']}[data.op];
  if(Object.keys(data).some(k=>!['op',...allowed].includes(k)))throw fail('Unknown directory field');
  const hiddenKey=`community-directory-hidden:${actor}`,hidden=await storage.get(hiddenKey)??[];
  if(data.op==='discover') {
    const {query='',category='',sort='active',offset=0}=data;
    if(typeof query!=='string'||query.length>80||category&&!discoveryCategories.includes(category)||!['active','new','members','name'].includes(sort)||!Number.isSafeInteger(offset)||offset<0||offset>512)throw fail('Invalid directory search');
    const q=query.trim().normalize('NFKC').toLowerCase(),results=[];
    for(const id of await storage.get('community-public')??[]) {
      if(hidden.includes(id))continue;
      const s=await storage.get(`community:${id}`);
      if(!listed(s)||category&&(s.category??'other')!==category)continue;
      const owner=await person(storage,s.owner);
      if(!owner||owner.blocked.includes(actor)||user.blocked.includes(s.owner))continue;
      if(q&&!`${s.name} ${s.description} ${(s.tags??[]).join(' ')}`.normalize('NFKC').toLowerCase().includes(q))continue;
      results.push({id:s.id,name:s.name,description:s.description,category:s.category??'other',tags:s.tags??[],members:Object.keys(s.members).length,
        rules:s.rules,rulesVersion:s.rulesVersion,createdAt:s.createdAt,lastActivity:await storage.get(`community-directory-active:${id}`)??s.createdAt,
        ...(s.branding?.icon?{icon:s.branding.icon}: {})});
    }
    results.sort((a,b)=>(sort==='name'?a.name.localeCompare(b.name):sort==='members'?b.members-a.members:sort==='new'?b.createdAt-a.createdAt:b.lastActivity-a.lastActivity)||a.id.localeCompare(b.id));
    const servers=results.slice(offset,offset+20);
    return {servers,more:offset+20<results.length,nextOffset:offset+servers.length};
  }
  if(typeof data.server!=='string'||! /^[A-Za-z0-9_-]{24}$/.test(data.server))throw fail('Invalid server');
  const s=await storage.get(`community:${data.server}`);
  if(data.op==='discovery-hide') {
    if(typeof data.hidden!=='boolean')throw fail('Choose hide or show');
    const next=hidden.filter(id=>id!==data.server);
    if(data.hidden){if(next.length>=256)throw fail('Directory hide storage is full',507);next.push(data.server);}
    await storage.put(hiddenKey,next);return {ok:true};
  }
  if(data.op==='discovery-report') {
    if(!listed(s))throw fail('Server unavailable',404);
    if(typeof data.reason!=='string'||!data.reason.trim()||data.reason.length>500||/[\u0000-\u001f]/.test(data.reason))throw fail('Describe the issue in up to 500 characters');
    const rate=`community-directory-report-rate:${actor}`,last=await storage.get(rate)??0;
    if(Date.now()-last<60000)throw fail('Please wait a minute before another directory report',429);
    const key=`community-directory-reports:${s.id}`,rows=await storage.get(key)??[];
    rows.push({actor,reason:data.reason.trim(),at:Date.now()});
    await storage.put(key,rows.slice(-50));await storage.put(rate,Date.now());return {ok:true};
  }
  if(!s||s.deleted||s.owner!==actor)throw fail('Only the server owner can review directory reports',403);
  return {reports:await storage.get(`community-directory-reports:${s.id}`)??[]};
}
