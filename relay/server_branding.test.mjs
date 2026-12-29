import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {deflateSync} from 'node:zlib';
import {serverBrandImage,serverBrandAnimation} from './server_branding.mjs';

function png(width,height){
  const crc=bytes=>{let v=0xffffffff;for(const byte of bytes){v^=byte;for(let bit=0;bit<8;bit++)v=v&1?(v>>>1)^0xedb88320:v>>>1;}return(v^0xffffffff)>>>0;};
  const chunk=(name,data)=>{const type=Buffer.from(name),size=Buffer.alloc(4),check=Buffer.alloc(4);size.writeUInt32BE(data.length);check.writeUInt32BE(crc(Buffer.concat([type,data])));return Buffer.concat([size,type,data,check]);};
  const header=Buffer.alloc(13);header.writeUInt32BE(width,0);header.writeUInt32BE(height,4);header[8]=8;header[9]=6;
  const image=Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]),chunk('IHDR',header),chunk('IDAT',deflateSync(Buffer.alloc(height*(1+width*4)))),chunk('IEND',Buffer.alloc(0))]);
  return {data:image.toString('base64'),sha256:createHash('sha256').update(image).digest('hex')};
}
test('Valid compact PNG icon/banner and explicit removal pass',()=>{
  assert.deepEqual(serverBrandImage(png(128,128),'icon'),png(128,128));
  assert.deepEqual(serverBrandImage(png(512,128),'banner'),png(512,128));
  assert.equal(serverBrandImage(null,'icon'),null);
});
test('Image dimensions, digest, size, canonical encoding and schema are bounded',()=>{
  for(const [value,kind] of [[png(512,128),'icon'],[png(128,128),'banner'],[{...png(32,32),sha256:'0'.repeat(64)},'icon'],[{...png(32,32),extra:'no'},'icon'],[{data:'x'.repeat(50000),sha256:'0'.repeat(64)},'banner']])assert.throws(()=>serverBrandImage(value,kind));
});

function animation({width=1,height=1,frames=2,delay=10,extension=false}={}){
  const header=Buffer.from('47494638396101000100800000000000ffffff','hex');
  header.writeUInt16LE(width,6);header.writeUInt16LE(height,8);
  const frame=Buffer.from('21f904000a0000002c0000000001000100000202440100','hex');
  frame.writeUInt16LE(delay,4);
  const bytes=Buffer.concat([header,...(extension?[Buffer.from('21fe017800','hex')]:[]),...Array.from({length:frames},()=>frame),Buffer.from([59])]);
  return {data:bytes.toString('base64'),sha256:createHash('sha256').update(bytes).digest('hex')};
}

test('Server animation enforces timing, shape, frame, metadata and byte budgets',()=>{
  assert.deepEqual(serverBrandAnimation(animation(),'icon'),animation());
  assert.deepEqual(serverBrandAnimation(animation({width:64,height:16}),'banner'),animation({width:64,height:16}));
  assert.equal(serverBrandAnimation(null,'icon'),null);
  for(const [value,kind] of [
    [animation({width:65,height:65}),'icon'],[animation(),'banner'],
    [animation({frames:25}),'icon'],[animation({frames:1}),'icon'],
    [animation({delay:0}),'icon'],[animation({frames:5,delay:100}),'icon'],
    [animation({extension:true}),'icon'],[{...animation(),sha256:'0'.repeat(64)},'icon'],
  ])assert.throws(()=>serverBrandAnimation(value,kind));
});
