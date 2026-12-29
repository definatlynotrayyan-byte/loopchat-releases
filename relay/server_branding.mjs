import {createHash} from 'node:crypto';

export function serverBrandImage(value,kind){
  if(value===null)return null;
  const fail=()=>{throw Object.assign(new Error('Invalid server image'),{status:400});};
  if(!['icon','banner'].includes(kind)||!value||Object.keys(value).length!==2||typeof value.data!=='string'||value.data.length>(kind==='icon'?22000:43700)||typeof value.sha256!=='string'||!/^[a-f0-9]{64}$/.test(value.sha256)||!/^[-A-Za-z0-9+/]*={0,2}$/.test(value.data))fail();
  const bytes=Buffer.from(value.data,'base64');
  if(bytes.length<33||bytes.length>(kind==='icon'?16384:32768)||bytes.toString('base64')!==value.data||!bytes.subarray(0,8).equals(Buffer.from([137,80,78,71,13,10,26,10]))||bytes.toString('ascii',12,16)!=='IHDR'||createHash('sha256').update(bytes).digest('hex')!==value.sha256)fail();
  const width=bytes.readUInt32BE(16),height=bytes.readUInt32BE(20);
  if(width<1||height<1||kind==='icon'&&(width>128||height>128||width!==height)||kind==='banner'&&(width>512||height>128||width!==height*4))fail();
  return {data:value.data,sha256:value.sha256};
}

export function serverBrandAnimation(value,kind){
  if(value===null)return null;
  const invalid=()=>{throw Object.assign(new Error('Use a compact animation of up to 24 frames and 4 seconds'),{status:400});};
  if(!['icon','banner'].includes(kind)||!value||Object.keys(value).length!==2||typeof value.data!=='string'||value.data.length>21848||typeof value.sha256!=='string')invalid();
  const b=Buffer.from(value.data,'base64');
  if(b.length<24||b.length>16384||b.toString('base64')!==value.data||!['GIF87a','GIF89a'].includes(b.toString('ascii',0,6))||createHash('sha256').update(b).digest('hex')!==value.sha256)invalid();
  const w=b.readUInt16LE(6),h=b.readUInt16LE(8);
  if(!w||!h||w>64||h>64||(kind==='icon'?w!==h:w!==h*4))invalid();
  let offset=13+((b[10]&128)?3*(1<<((b[10]&7)+1)):0),frames=0,duration=0,delay=null;
  const blocks=()=>{let bytes=0;while(offset<b.length){const n=b[offset++];if(!n)return bytes;if(offset+n>b.length)invalid();bytes+=n;offset+=n;}invalid();};
  while(offset<b.length){
    const type=b[offset++];
    if(type===59&&frames>=2&&delay===null&&offset===b.length)return {data:value.data,sha256:value.sha256};
    if(type===33){
      const label=b[offset++];
      if(label===249){if(delay!==null||offset+6>b.length||b[offset]!==4||b[offset+5]!==0)invalid();delay=b.readUInt16LE(offset+2);if(delay<2||delay>100||(duration+=delay)>400)invalid();offset+=6;}
      else if(label===255){if(offset+17>b.length||b[offset]!==11||b.toString('ascii',offset+1,offset+12)!=='NETSCAPE2.0'||b[offset+12]!==3||b[offset+13]!==1||b[offset+16]!==0)invalid();offset+=17;}
      else invalid();
    }else if(type===44){
      if(delay===null||offset+9>b.length||++frames>24)invalid();delay=null;
      const x=b.readUInt16LE(offset),y=b.readUInt16LE(offset+2),fw=b.readUInt16LE(offset+4),fh=b.readUInt16LE(offset+6),packed=b[offset+8];
      if(!fw||!fh||x+fw>w||y+fh>h)invalid();offset+=9;
      if(packed&128)offset+=3*(1<<((packed&7)+1));
      if(offset>=b.length||b[offset]<2||b[offset]>8)invalid();offset++;
      if(!blocks())invalid();
    }else invalid();
  }
  invalid();
}
