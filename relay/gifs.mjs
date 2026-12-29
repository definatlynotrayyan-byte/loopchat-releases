// Optional publisher feature. Never forward request credentials or client headers.
const paths = { featured: ['limit','pos'], search: ['q','limit','pos'], posts: ['ids'], registershare: ['id','q'] };
const maxBytes = 512 * 1024;
export async function gifs(request, env, send = fetch) {
  const fail = status => new Response(null, { status });
  const url = new URL(request.url);
  const method = url.pathname.slice('/gifs/v2/'.length);
  const key = env.KLIPY_API_KEY;
  if (!key || !env.GIF_LIMITER || !Object.hasOwn(paths, method)) return fail(404);
  if (request.method !== 'GET' || url.search.length > 4096) return fail(400);
  const args = new URLSearchParams({ contentfilter: 'high', media_filter: 'gif,tinygif', key });
  for (const [k,v] of url.searchParams) {
    if (k === 'contentfilter' || k === 'media_filter') continue;
    if (!paths[method].includes(k) || args.has(k) ||
        /[\x00-\x1f]/.test(v) || v.length > (k === 'pos' ? 1024 : 120) ||
        (k === 'limit' && v !== '12') ||
        (['id','ids'].includes(k) && !/^[\w-]{1,100}$/.test(v))) return fail(400);
    args.set(k,v);
  }
  if ((method === 'search' && !args.get('q')) || (method === 'posts' && !args.has('ids')) ||
      (method === 'registershare' && !args.has('id'))) return fail(400);
  try {
    const rate = await env.GIF_LIMITER.limit({ key: request.headers.get('CF-Connecting-IP') || 'unknown' });
    if (!rate.success) return fail(429);
    const upstream = new URL('https://api.klipy.com/v2/' + method);
    upstream.search = args.toString();
    const reply = await send(upstream, { redirect: 'error', signal: AbortSignal.timeout(10000) });
    if (!reply.ok || !reply.body) return fail(reply.status === 429 ? 429 : 502);
    const reader = reply.body.getReader();
    const data = new Uint8Array(maxBytes);
    let size = 0;
    while (true) {
      const {done,value} = await reader.read();
      if (done) break;
      if (size + value.length > maxBytes) { await reader.cancel(); return fail(502); }
      data.set(value, size);
      size += value.length;
    }
    const result = JSON.parse(new TextDecoder().decode(data.subarray(0,size)));
    // Keep only fields used by the client. Drop provider diagnostics and metadata.
    const items = Array.isArray(result.results) ? result.results.slice(0,12).map(item => {
      const formats = {};
      for (const name of ['gif','tinygif']) {
        const media = item.media_formats?.[name];
        if (media) formats[name] = { url: media.url, dims: media.dims, size: media.size };
      }
      return { id: item.id, title: item.title, itemurl: item.itemurl ?? item.url, media_formats: formats };
    }) : [];
    const body = JSON.stringify({ results: items, next: typeof result.next === 'string' ? result.next : '' });
    if (body.includes(key) || body.includes(encodeURIComponent(key))) return fail(502);
    return new Response(body, { headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  } catch { return fail(502); }
}
