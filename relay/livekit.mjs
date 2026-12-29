import {createHmac,randomBytes} from 'node:crypto';

const fail=(message,status=503)=>Object.assign(new Error(message),{status});
const encode=value=>Buffer.from(JSON.stringify(value)).toString('base64url');

// Diagnostic categories are fixed strings; never retain provider URLs, tokens,
// credentials or raw exceptions in account-visible service status.
function transportCode(error){
  const message=String(error?.message??'');
  if(/Illegal invocation|receiver/i.test(message))return 'invalid_receiver';
  if(/timeout|abort/i.test(error?.name??''))return 'timeout';
  if(/different request|on behalf of/i.test(message))return 'request_context';
  if(/outside.*(?:request|handler)|global scope/i.test(message))return 'outside_request';
  if(/redirect/i.test(message))return 'redirect';
  if(/not (?:a function|implemented)|not supported|unsupported/i.test(message))return 'unsupported_runtime';
  if(/invalid.*(?:url|scheme)|URL.*invalid/i.test(message))return 'invalid_url';
  if(/DNS|resolve.*host|ENOTFOUND/i.test(message))return 'dns';
  if(/certificate|TLS|SSL/i.test(message))return 'tls';
  if(/connection.*(?:lost|closed|reset|refused)|ECONN/i.test(message))return 'connection';
  return 'network';
}

/** LiveKit's documented JWT/Twirp protocols. Secrets exist only in Worker env. */
export class LiveKitService {
  constructor(env,fetcher=(...args)=>fetch(...args)){
    this.key=env.LIVEKIT_API_KEY;this.secret=env.LIVEKIT_API_SECRET;
    this.url=env.LIVEKIT_URL;this.fetcher=fetcher;
  }
  get configured(){
    if(typeof this.key!=='string'||typeof this.secret!=='string'||this.secret.length<24)return false;
    try{const u=new URL(this.url);return u.protocol==='wss:'&&u.hostname.endsWith('.livekit.cloud')&&!u.username&&!u.password&&!u.search&&!u.hash&&u.pathname==='/';}catch{return false;}
  }
  token(identity,video,{ttl=45,notBefore=Math.floor(Date.now()/1000)-1,metadata}={}){
    if(!this.configured)throw fail('Live calls are not configured yet');
    const now=Math.floor(Date.now()/1000),header=encode({alg:'HS256',typ:'JWT'});
    const payload=encode({iss:this.key,...(identity?{sub:identity}:{}),...(metadata?{metadata}:{}),iat:now,nbf:notBefore,exp:now+ttl,jti:randomBytes(16).toString('base64url'),video});
    const signed=`${header}.${payload}`;
    return `${signed}.${createHmac('sha256',this.secret).update(signed).digest('base64url')}`;
  }
  async rpc(method,body,{room}={}){
    if(!['CreateRoom','DeleteRoom','RemoveParticipant','UpdateParticipant','ListParticipants'].includes(method))throw fail('Unsupported media operation');
    const create=['CreateRoom','DeleteRoom'].includes(method);
    const grant=create?{roomCreate:true}:{roomAdmin:true,room};
    const url=new URL(`/twirp/livekit.RoomService/${method}`,this.url.replace('wss:','https:'));
    let response;
    // workerd does not implement redirect:'error'. Manual plus an explicit
    // rejection preserves the same no-credential-forwarding policy.
    try{response=await this.fetcher(url,{method:'POST',redirect:'manual',headers:{Authorization:`Bearer ${this.token(null,grant)}`,'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(8000)});}catch(error){
      const code=transportCode(error);
      throw Object.assign(fail('Call service could not be reached. Your messages are unaffected.'),{providerCode:code});
    }
    if(response.status>=300&&response.status<400){
      await response.body?.cancel();
      throw Object.assign(fail('Call service returned an unexpected redirect.'),{providerStatus:response.status,providerCode:'redirect'});
    }
    const size=Number(response.headers.get('Content-Length')??0);
    if(size>128*1024)throw fail('Call service response was too large');
    let text='';const reader=response.body?.getReader();let bytes=0;
    if(reader)try{const decoder=new TextDecoder();for(;;){const {done,value}=await reader.read();if(done)break;bytes+=value.byteLength;if(bytes>128*1024){await reader.cancel();throw fail('Call service response was too large');}text+=decoder.decode(value,{stream:true});}text+=decoder.decode();}finally{reader.releaseLock();}
    if(!response.ok){
      let code;try{code=JSON.parse(text).code;}catch{}
      if(code==='not_found'&&['DeleteRoom','RemoveParticipant'].includes(method))return {};
      throw Object.assign(fail(response.status===429?'The free call service is at capacity. Try again later.':'Call service could not complete this action.'),{providerStatus:response.status,providerCode:typeof code==='string'&&/^[a-z_]{1,40}$/.test(code)?code:'unknown'});
    }
    try{return JSON.parse(text);}catch{throw fail('Invalid call service response');}
  }
  create(room){return this.rpc('CreateRoom',{name:room,empty_timeout:60,departure_timeout:15,max_participants:64});}
  remove(room,identity){
    // Explicit cutoff closes Cloud's default one-minute revocation grace,
    // including unused/refreshed tokens and participants already disconnected.
    return this.rpc('RemoveParticipant',{room,identity,revoke_token_ts:Math.floor(Date.now()/1000)+1},{room});
  }
  close(room){return this.rpc('DeleteRoom',{room});}
}
