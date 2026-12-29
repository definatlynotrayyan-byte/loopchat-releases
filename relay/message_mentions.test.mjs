import {test} from 'node:test';
import assert from 'node:assert/strict';
import {resolveMentions} from './message_mentions.mjs';
const a='a'.repeat(64),b='b'.repeat(64),c='c'.repeat(64),role='r'.repeat(24);
const server={members:{[a]:{roles:[]},[b]:{roles:[role]},[c]:{roles:[role]}},roles:{[role]:{mentionable:true}}};
const roster={[a]:{},[b]:{}},empty={users:[],roles:[],everyone:false,here:false};
test('Mentions resolve stable IDs only within authorized recipients; roles never leak private channel membership',()=>{
  assert.deepEqual(resolveMentions({...empty,roles:[role]},server,{},a,roster,new Set(),()=>false),[b]);
  assert.throws(()=>resolveMentions({...empty,users:[c]},server,{},a,roster,new Set(),()=>false),{status:403});
  assert.throws(()=>resolveMentions({...empty,everyone:true},server,{},a,roster,new Set(),()=>false),{status:403});
  assert.deepEqual(resolveMentions({...empty,here:true},server,{},a,roster,new Set(['mentionEveryone']),id=>id===b),[b]);
  assert.deepEqual(resolveMentions({...empty,users:[a,b],roles:[role],everyone:true},server,{},a,roster,new Set(['mentionEveryone']),()=>true),[b]);
});
test('Mentions reject forged roles, duplicates, extra fields and excessive expressions',()=>{
  for(const mentions of [{...empty,roles:['x'.repeat(24)]},{...empty,users:[b,b]},{...empty,extra:true},{...empty,users:Array(11).fill(b)}]) {
    assert.throws(()=>resolveMentions(mentions,server,{},a,roster,new Set(),()=>false));
  }
  assert.throws(()=>resolveMentions({...empty,roles:[role]},{...server,roles:{[role]:{mentionable:false}}},{},a,roster,new Set(),()=>false),{status:403});
});
