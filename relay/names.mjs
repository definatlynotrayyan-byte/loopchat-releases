const fail=(message,status=400)=>Object.assign(new Error(message),{status});
const reserved=new Set(['admin','administrator','system','support','moderator','loopchat','deleted_user']);
export function canonicalHandle(input,{allowReserved=false}={}) {
  if(typeof input!=='string')throw fail('Invalid username');
  const value=input.normalize('NFKC').trim().replace(/^@/,'').toLowerCase();
  if(!/^[a-z0-9_]{3,24}$/.test(value)||!allowReserved&&reserved.has(value))throw fail('Use an available handle of 3–24 Latin letters, numbers or underscores');
  return value;
}
// A deliberately conservative Latin-script policy avoids pretending to solve
// every Unicode confusable. Accents, width, case and whitespace collide.
export function canonicalName(input) {
  if(typeof input!=='string')throw fail('Invalid display name');
  const name=input.normalize('NFKC').trim().replace(/\s+/gu,' ');
  if(!name || name.length>48 || !/^[\p{Script=Latin}\p{M}0-9 _.'-]+$/u.test(name))throw fail('Display names use 1–48 Latin letters, numbers, spaces or . _ -');
  const key=name.normalize('NFKD').replace(/\p{M}/gu,'').toLowerCase();
  if(reserved.has(key.replace(/ /g,'')))throw fail('This display name is reserved');
  return {name,key};
}
export async function claimName(storage,user,input) {
  const {name,key}=canonicalName(input);
  await storage.transaction(async tx=>{
    const owner=await tx.get(`display:${key}`);
    if(owner && owner!==user.id)throw fail('That display name is already taken',409);
    if(user.displayKey && user.displayKey!==key)await tx.delete(`display:${user.displayKey}`);
    await tx.put({[`display:${key}`]:user.id,[`user:${user.username}`]:{...user,displayName:name,displayKey:key,displayNameReview:false,displayNameConfirmed:true}});
  });
  return {displayName:name};
}

// Reserve legacy aliases atomically, retaining the old label and identity if a
// collision needs review. A stale restored profile cannot undo a prior claim.
export async function migrateLegacyName(storage,user,input) {
  return storage.transaction(async tx=>{
    const current=await tx.get(`user:${user.username}`);
    if(!current || current.id!==user.id)throw fail('Identity mismatch',401);
    if(current.displayKey && (current.displayNameConfirmed===true || input===undefined))return current;
    const original=input??current.displayName??current.username;
    let selected,review=false;
    try { selected=canonicalName(original); } catch { review=true; }
    if(selected){const owner=await tx.get(`display:${selected.key}`);if(owner&&owner!==user.id){selected=null;review=true;}}
    if(!selected){
      for(let i=8;i<=20;i+=4){
        const candidate=canonicalName(`${current.username} ${user.id.slice(0,i)}`);
        const owner=await tx.get(`display:${candidate.key}`);
        if(!owner||owner===user.id){selected=candidate;break;}
      }
      if(!selected)throw fail('Choose another display name',409);
    }
    if(current.displayKey && current.displayKey!==selected.key && await tx.get(`display:${current.displayKey}`)===user.id)await tx.delete(`display:${current.displayKey}`);
    const next={...current,displayName:selected.name,displayKey:selected.key,displayNameConfirmed:true,
      ...(review?{displayNameReview:true,legacyDisplayName:original}: {})};
    await tx.put({[`display:${selected.key}`]:user.id,[`user:${user.username}`]:next});
    return next;
  });
}
