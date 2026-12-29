// workerd resets a Durable Object if a blockConcurrencyWhile callback throws.
// Return the outcome through the gate, then reject outside it so an expected
// permission/cutoff error remains a normal authenticated API response.
export async function reenter(ctx,work){
  const outcome=await ctx.blockConcurrencyWhile(async()=>{
    try{return {ok:true,value:await work()};}
    catch(error){return {ok:false,error};}
  });
  if(!outcome.ok)throw outcome.error;
  return outcome.value;
}
