import {verify,createHash} from 'node:crypto';
const fail=(message,status=400)=>Object.assign(new Error(message),{status});
export async function logout(service,request,body,certificate,id) {
  if(Object.keys(body).length!==3 || typeof body.payload!=='string' || body.payload.length>4096 || typeof body.signature!=='string' || !verify('RSA-SHA256',Buffer.from(`LoopChat directory logout v1\n/v2/directory/session-logout\n${body.payload}`),certificate.publicKey,Buffer.from(body.signature,'base64')))throw fail('Invalid logout authorization',401);
  let data;try{data=JSON.parse(body.payload);}catch{throw fail('Invalid logout');}
  if(Object.keys(data).length!==4 || data.identity!==id || data.decision!=='logout' || data.audience!==new URL(request.url).origin || !/^[A-Za-z0-9_-]{24}$/.test(data.nonce??''))throw fail('Invalid logout');
  const storage=service.ctx.storage,key=`logout:${id}`,used=await storage.get(key)??[];
  if(!await storage.get(`identity:${id}`))return {ok:true,identity:id};
  const token=createHash('sha256').update(body.payload).digest('hex');
  if(!used.includes(token) && used.length>=1024)throw fail('Notification revocation history is full; local logout remains available',507);
  if(!used.includes(token))await storage.transaction(async tx=>{
    await tx.delete(`push:${id}`);await tx.delete(`background:${id}`);await tx.delete(`foreground:${id}`);
    await tx.put(key,[...used,token]);
  });
  for(const socket of service.ctx.getWebSockets?.(`alert:${id}`)??[])socket.close(1000,'Logged out');
  for(const socket of service.ctx.getWebSockets?.(`event:${id}`)??[])socket.close(1000,'Logged out');
  return {ok:true,identity:id};
}
