import {createHash,X509Certificate} from 'node:crypto';

// The foreground bearer still grants no write access: every operation passes
// through the same one-use challenge, RSA proof and authorization as HTTPS.
const actions=new Set(['mail-send','mail-fetch','mail-ack','mail-status']);
export async function mailRpc(directory,ws,message){
  const started=performance.now();
  let scope,frame;
  try{
    scope=ws.deserializeAttachment?.();
    if(scope?.delivery!=='sealed-v1'||typeof message!=='string'||Buffer.byteLength(message)>65536)throw Error();
    frame=JSON.parse(message);
    if(frame?.kind!=='rpc'||!/^[A-Za-z0-9_-]{24}$/.test(frame.id??'')||!actions.has(frame.action)||
      !frame.body||typeof frame.body.certificate!=='string'||frame.body.certificate.length>8192||
      createHash('sha256').update(new X509Certificate(frame.body.certificate).raw).digest('hex')!==scope.account)throw Error();
    const registration=await directory.ctx.storage.get(`foreground:${scope.account}`);
    if(!registration||registration.delivery!=='sealed-v1'||registration.until<Date.now()||registration.hash!==scope.registration)throw Error();
  }catch{try{ws.close(1008,'Invalid signed mail request');}catch{}return;}
  const pending=directory.streamPending??=new WeakMap();
  const count=pending.get(ws)??0;
  if(count>=8){try{ws.close(1013,'Too many pending requests');}catch{}return;}
  pending.set(ws,count+1);
  try{
    const response=await directory.fetch(new Request(`${scope.origin}/v2/directory/${frame.action}`,{
      method:'POST',headers:{'Content-Type':'application/json','CF-Connecting-IP':scope.ip??'local'},body:JSON.stringify(frame.body),
    }));
    const body=await response.json();
    const reply=JSON.stringify({account:scope.account,kind:'rpc-result',id:frame.id,status:response.status,
      body,nextNonce:response.headers.get('X-LoopChat-Nonce'),
      ...(frame.trace==='latency-v1'?{processingMs:performance.now()-started}:{})});
    // A large backlog belongs on the bounded HTTPS reconciliation path.
    if(Buffer.byteLength(reply)>65536)ws.send(JSON.stringify({account:scope.account,kind:'rpc-result',id:frame.id,status:413,body:{error:'Use inbox reconciliation'}}));
    else ws.send(reply);
  }catch{try{ws.close(1011,'Mail connection interrupted');}catch{}}
  finally{pending.set(ws,Math.max(0,(pending.get(ws)??1)-1));}
}
