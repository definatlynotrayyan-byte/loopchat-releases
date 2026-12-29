import { createHash, sign } from 'node:crypto';

// FCM carries a generic wake-up hint only; messages stay in encrypted mailboxes.
export class PushSender {
  constructor(secret, http = (...args)=>fetch(...args)) { this.secret = secret; this.http = http; this.access = null; }
  async send(token, account, chat, actor, {kind='message',until,platform='android',preferences}={}) {
    if (!this.secret) return false;
    const apple=platform==='apple';
    if(apple&&kind!=='call-ended'&&(!preferences||!preferences.enabled||preferences.doNotDisturb||
      preferences.muted?.includes(chat)||preferences.muted?.includes(actor)||
      kind==='call'&&!preferences.incomingCalls))return false;
    const service = JSON.parse(this.secret);
    if (!/^[a-z][a-z0-9-]{4,62}$/.test(service.project_id) || !/^[A-Za-z0-9._-]+@[a-z0-9-]+\.iam\.gserviceaccount\.com$/.test(service.client_email)) throw Error('Invalid push configuration');
    const now = Math.floor(Date.now()/1000);
    if (!this.access || this.access.until < now + 60) {
      const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
      const claims = `${encode({alg:'RS256',typ:'JWT'})}.${encode({iss:service.client_email,scope:'https://www.googleapis.com/auth/firebase.messaging',aud:'https://oauth2.googleapis.com/token',iat:now,exp:now+3600})}`;
      const jwt = `${claims}.${sign('RSA-SHA256',Buffer.from(claims),service.private_key).toString('base64url')}`;
      const response = await this.http('https://oauth2.googleapis.com/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion:jwt}),signal:AbortSignal.timeout(10000)});
      if (!response.ok) throw Error('Push authorization unavailable');
      const data=await response.json();
      if (typeof data.access_token !== 'string' || data.access_token.length > 8192) throw Error('Invalid push authorization');
      this.access={token:data.access_token,until:now+Math.min(Number(data.expires_in)||300,3600)};
    }
    const call=kind==='call',ended=kind==='call-ended',event=kind==='event';
    const apns=apple&&ended?{headers:{'apns-push-type':'background','apns-priority':'5','apns-expiration':String(now+60)},payload:{aps:{'content-available':1}}}:apple?{headers:{'apns-push-type':'alert','apns-priority':'10',
      'apns-expiration':String(call?now+60:event?Math.max(now+1,Math.min(now+600,Math.floor(Number(until)/1000))):now+604800),
      'apns-collapse-id':createHash('sha256').update(`${kind}:${chat}`).digest('hex')},
      payload:{aps:{alert:{title:'LoopChat',body:call?'You have an incoming LoopChat call.':event?
        'A LoopChat event starts soon.':'You have new messages. Open LoopChat to read them.'},
        ...(preferences.sound?{sound:'default'}:{}),'content-available':1,'thread-id':chat}}}:null;
    const response = await this.http(`https://fcm.googleapis.com/v1/projects/${service.project_id}/messages:send`,{method:'POST',headers:{Authorization:`Bearer ${this.access.token}`,'Content-Type':'application/json'},body:JSON.stringify({message:{token,...(apns?{apns}:{}),data:{account,chat,...(actor?{actor}:{}),...(call||ended||event?{kind,until:String(until)}:{})},android:{priority:'high',ttl:call||ended?'60s':event?`${Math.max(1,Math.min(600,Math.floor((Number(until)-Date.now())/1000)))}s`:'604800s',collapse_key:call||ended?`call:${chat}`:event?`event:${chat}`:chat}}}),signal:AbortSignal.timeout(10000)});
    if (!response.ok) throw Error('Push delivery unavailable');
    return true;
  }
}
