import {test} from 'node:test';
import assert from 'node:assert/strict';
import {gifs} from './gifs.mjs';
const req = path => new Request('https://relay.example.org/gifs/v2/' + path);
const env = {KLIPY_API_KEY:'fixture-only', GIF_LIMITER:{limit:async()=>({success:true})}};
test('search uses a fixed host and redacts provider diagnostics',async()=>{
 const r=await gifs(req('search?q=hello&limit=12'),env,async(u,opts)=>{
   assert.equal(u.origin,'https://api.klipy.com');
   assert.equal(opts.redirect,'error');
   assert.equal(u.searchParams.get('key'),env.KLIPY_API_KEY);
   assert.equal(u.searchParams.get('contentfilter'),'high');
   return Response.json({debug:env.KLIPY_API_KEY,results:[{id:'1',title:'hello',itemurl:'https://klipy.com/gif'}]});
 });
 assert.equal(r.status,200);
 const body=await r.text();
 assert.ok(!body.includes(env.KLIPY_API_KEY));
 assert.equal(JSON.parse(body).results[0].title,'hello');
});
test('missing secrets, rate limits, key injection and oversized responses fail closed',async()=>{
 assert.equal((await gifs(req('featured'),{})).status,404);
 const limited={...env,GIF_LIMITER:{limit:async()=>({success:false})}};
 assert.equal((await gifs(req('featured'),limited)).status,429);
 for(const bad of ['search?key=x&q=test','search?q=a&q=b','posts?ids=1,2','registershare?url=x']){
   assert.equal((await gifs(req(bad),env)).status,400);
 }
 for(const next of [env.KLIPY_API_KEY,'a'.repeat(530000)]){
   const r=await gifs(req('featured'),env,async()=>Response.json({next}));
   assert.equal(r.status,502);assert.equal(await r.text(),'');
 }
});
