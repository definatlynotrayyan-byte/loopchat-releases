import {test} from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync} from 'node:crypto';
import {PushSender} from './push.mjs';
import {applePushPreferences,pushOptions} from './push_registration.mjs';

const preferences={enabled:true,doNotDisturb:false,sound:true,incomingCalls:true,muted:[]};
function sender(){
  const {privateKey}=generateKeyPairSync('rsa',{modulusLength:2048});
  const service={project_id:'loopchat-test',client_email:'push@loopchat-test.iam.gserviceaccount.com',
    private_key:privateKey.export({type:'pkcs8',format:'pem'})};
  const messages=[];
  return {messages,push:new PushSender(JSON.stringify(service),async(url,options)=>{
    if(url==='https://oauth2.googleapis.com/token')return Response.json({access_token:'synthetic_access',expires_in:3600});
    messages.push(JSON.parse(options.body).message);return Response.json({name:'synthetic-message'});
  })};
}

test('Apple generic APNs alerts carry no text/credentials; Android retains data-only delivery',async()=>{
  const {push,messages}=sender(),account='a'.repeat(64),chat='b'.repeat(64);
  await push.send('synthetic-token',account,chat,undefined,{platform:'apple',preferences});
  const apple=messages[0];
  assert.equal(apple.apns.headers['apns-push-type'],'alert');
  assert.equal(apple.apns.headers['apns-priority'],'10');
  assert.equal(Buffer.byteLength(apple.apns.headers['apns-collapse-id']),64);
  assert.deepEqual(apple.data,{account,chat});
  assert.equal(apple.apns.payload.aps.alert.title,'LoopChat');
  assert.equal(apple.apns.payload.aps.alert.body,'You have new messages. Open LoopChat to read them.');
  assert.equal(apple.apns.payload.aps['content-available'],1);
  assert.equal(apple.apns.payload.aps.sound,'default');
  assert.equal(apple.apns.payload.aps.badge,undefined); // Do not invent unread counts.
  assert.equal(apple.notification,undefined);
  await push.send('synthetic-token',account,chat);
  assert.equal(messages[1].apns,undefined);
  assert.equal(messages[1].notification,undefined);
});

test('Apple mute, DND, disabled alerts and incoming-call preferences stop push before network access',async()=>{
  let requests=0;
  const push=new PushSender('not parsed when blocked',async()=>{requests++;throw Error('Unexpected network request');});
  for(const prefs of [null,{...preferences,enabled:false},{...preferences,doNotDisturb:true},
    {...preferences,muted:['chat']},{...preferences,muted:['actor']}]){
    assert.equal(await push.send('token','account','chat','actor',{platform:'apple',preferences:prefs}),false);
  }
  assert.equal(await push.send('token','account','chat','actor',{
    platform:'apple',kind:'call',preferences:{...preferences,incomingCalls:false},
  }),false);
  assert.equal(requests,0);
});

test('Apple quiet call/event expiry and registration options survive all sender call sites',async()=>{
  const {push,messages}=sender();
  const registration={platform:'apple',preferences:{...preferences,sound:false}};
  for(const kind of ['call','event']){
    await push.send('token','account','chat','actor',pushOptions(registration,{kind,until:Date.now()+120000}));
    const message=messages.at(-1);
    assert.equal(message.data.kind,kind);
    assert.equal(message.apns.payload.aps.sound,undefined);
    assert.ok(Number(message.apns.headers['apns-expiration'])>Date.now()/1000);
    assert.ok(Number(message.apns.headers['apns-expiration'])<=Date.now()/1000+121);
  }
  assert.deepEqual(pushOptions({token:'legacy'}, {kind:'call'}),{kind:'call'});
});

test('Signed Apple preference schema is bounded and never stores unexpected data',()=>{
  assert.deepEqual(applePushPreferences({...preferences,muted:['abc','abc'],secret:'discard'}),{...preferences,muted:['abc']});
  for(const bad of [null,{},[],{...preferences,sound:'yes'},{...preferences,muted:Array(501).fill('a')},
    {...preferences,muted:['https://host/path']},{...preferences,muted:['x'.repeat(129)]}]){
    assert.throws(()=>applePushPreferences(bad),/Invalid notification preferences/);
  }
});
