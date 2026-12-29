// Literal rules are paged separately from server metadata: no fixed rule-count
// cap and no message plaintext, attachment or encryption key sent to the host.
import {createHash} from 'node:crypto';
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const identifier=/^[A-Za-z0-9_-]{24}$/;
const prefix=s=>`community-word:${s}:`;
const duplicate=(s,word)=>`community-word-name:${s}:${createHash('sha256').update(word).digest('hex')}`;
const allowed=(data,keys)=>{if(Object.keys(data).some(k=>!['op','server',...keys].includes(k)))throw fail('Unknown banned-word field');};
export function normalizedWord(value){
  if(typeof value!=='string'||value.length>120||/[\p{C}]/u.test(value))throw fail('Use a word or phrase of 1–120 characters.');
  const word=value.trim().replace(/\s+/gu,' ').toLowerCase();
  if(!word)throw fail('Oops! Add the word or phrase first.');return word;
}
export function requireWordVersion(server,data){
  if((server.wordRuleCount??0)>0&&data.wordVersion===undefined)throw fail('Update LoopChat to use this server’s banned-word rules.',426);
  if(data.wordVersion!==undefined&&data.wordVersion!==(server.wordRuleVersion??0))throw fail('Banned-word rules changed. Refresh and try again.',409);
}
export async function wordRequest(directory,actor,data,permissions,{project,indexMember,removeMember,audit,budget}){
  const storage=directory.ctx.storage;
  if(data.op==='word-violation'){
    allowed(data,['channel','rule','version','event']);
    if(!identifier.test(data.event??''))throw fail('Invalid moderation attempt');
    const retry=await storage.get(`community-word-attempt:${data.server}:${actor}`);
    if(retry?.event===data.event){
      if(retry.rule!==data.rule||retry.version!==data.version||retry.channel!==data.channel)throw fail('Moderation attempt changed',409);
      const current=await storage.get(`community:${data.server}`);
      if(current?.members[actor]&&current.members[actor].joinedAt!==retry.joinedAt)throw fail('This attempt belongs to an earlier server membership.',409);
      return retry.answer;
    }
  }
  const server=await storage.get(`community:${data.server}`);
  if(!server||server.deleted||!server.members[actor])throw fail('Server unavailable',403);
  if(data.op==='word-list'){
    allowed(data,['after']);
    if(data.after!==undefined&&!identifier.test(data.after))throw fail('Invalid rule cursor');
    const base=prefix(server.id),rows=await storage.list({prefix:base,...(data.after?{start:base+data.after+'\0'}:{}),limit:100});
    return {rules:[...rows.values()].map(({bytes,...rule})=>rule),version:server.wordRuleVersion??0,more:rows.size===100,after:rows.size?[...rows.values()].at(-1).id:null};
  }
  let answer;
  await storage.transaction(async tx=>{
    const s=await tx.get(`community:${data.server}`);
    if(!s||s.deleted||!s.members[actor])throw fail('Server unavailable',403);
    if(data.op==='word-set'||data.op==='word-delete'){
      allowed(data,data.op==='word-set'?['revision','rule','word','action','minutes']:['revision','rule']);
      if(s.owner!==actor)throw fail('Only the server owner can change banned words.',403);
      if(s.revision!==data.revision)throw fail('Server changed. Refresh and try again.',409);
      if(!identifier.test(data.rule??''))throw fail('Invalid word rule');
      const key=prefix(s.id)+data.rule,previous=await tx.get(key);
      let rule=null;
      if(data.op==='word-set'){
        const word=normalizedWord(data.word);
        if(!['block','timeout','kick','ban'].includes(data.action))throw fail('Choose a valid punishment');
        if(data.action==='timeout'&&(!Number.isInteger(data.minutes)||data.minutes<1||data.minutes>40320)||data.action!=='timeout'&&data.minutes!==undefined)throw fail('Choose 1–40,320 timeout minutes.');
        const existing=await tx.get(duplicate(s.id,word));
        if(existing&&existing!==data.rule)throw fail('That word already has a rule. Edit it instead.',409);
        rule={id:data.rule,word,action:data.action,...(data.action==='timeout'?{minutes:data.minutes}:{})};
        rule.bytes=Buffer.byteLength(JSON.stringify(rule))+256;
      }else if(!previous)throw fail('This rule was already removed.',404);
      const used=await tx.get('community-storage-bytes')??0,newUsed=Math.max(0,used-(previous?.bytes??0))+(rule?.bytes??0);
      if(newUsed>budget)throw fail('Server storage is full. Remove unused rules or content first.',507);
      if(previous)await tx.delete(duplicate(s.id,previous.word));
      if(rule){await tx.put(key,rule);await tx.put(duplicate(s.id,rule.word),rule.id);}else await tx.delete(key);
      await tx.put('community-storage-bytes',newUsed);
      s.wordRuleCount=Math.max(0,(s.wordRuleCount??0)+(previous?0:1)-(rule?0:1));
      s.wordRuleVersion=(s.wordRuleVersion??0)+1;
      audit(s,actor,data.op,data.rule);
    }else if(data.op==='word-violation'){
      const previous=await tx.get(`community-word-attempt:${s.id}:${actor}`);
      if(previous?.event===data.event){
        if(previous.rule!==data.rule||previous.version!==data.version||previous.channel!==data.channel||s.members[actor].joinedAt!==previous.joinedAt)throw fail('Moderation attempt changed',409);
        answer=previous.answer;return;
      }
      if(!identifier.test(data.rule??'')||data.version!==(s.wordRuleVersion??0))throw fail('Banned-word rules changed. Refresh and try again.',409);
      const channel=s.channels[data.channel];
      if(!channel||!['text','announcement'].includes(channel.type)||!permissions(s,actor,channel).has('send'))throw fail('You cannot send in this channel.',403);
      const rule=await tx.get(prefix(s.id)+data.rule);
      if(!rule)throw fail('Rule unavailable',409);
      let until=null;
      const joinedAt=s.members[actor].joinedAt;
      // A sending account can only request its own configured consequence.
      // It can never name another target or remove the server owner.
      const action=actor===s.owner?'block':rule.action;
      if(action==='timeout'){
        until=Math.max(s.members[actor].timeoutUntil??0,Date.now()+rule.minutes*60000);
        s.members[actor].timeoutUntil=until;
      }
      if(action==='kick'||action==='ban'){
        if(action==='ban'&&!s.banned.includes(actor)&&s.banned.length>=512)throw fail('Ban list is full. The message is blocked.',507);
        delete s.members[actor];removeMember(s,actor);
        if(action==='ban'&&!s.banned.includes(actor))s.banned.push(actor);
        await indexMember(tx,actor,s.id,false);
      }
      audit(s,actor,`word-${action}`,rule.id);
      answer={action,until,blocked:true,changedMetadata:true,...(!s.members[actor]?{removed:s.id}:{})};
      await tx.put(`community-word-attempt:${s.id}:${actor}`,{event:data.event,rule:data.rule,version:data.version,channel:data.channel,joinedAt,answer});
    }else throw fail('Unknown banned-word operation');
    s.revision++;await tx.put(`community:${s.id}`,s);
    answer??={changedMetadata:true};
    if(s.members[actor])answer={...answer,server:project(s,actor)};
  });
  return answer;
}

export async function collectWordGarbage(storage){
  const jobs=await storage.list({prefix:'community-word-gc:',limit:1});
  for(const [job,server]of jobs){
    const rows=await storage.list({prefix:prefix(server),limit:50});
    const attempts=await storage.list({prefix:`community-word-attempt:${server}:`,limit:50});
    await storage.transaction(async tx=>{
      let released=0;
      for(const [key,rule]of rows){await tx.delete(key);await tx.delete(duplicate(server,rule.word));released+=rule.bytes??0;}
      for(const key of attempts.keys())await tx.delete(key);
      await tx.put('community-storage-bytes',Math.max(0,(await tx.get('community-storage-bytes')??0)-released));
      if(rows.size<50&&attempts.size<50)await tx.delete(job);
    });
  }
  return (await storage.list({prefix:'community-word-gc:',limit:1})).size>0;
}
