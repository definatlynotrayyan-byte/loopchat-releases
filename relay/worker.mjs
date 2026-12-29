import { gifs } from './gifs.mjs';
// Cloudflare Workers entry point. No third-party runtime libraries.
export { LoopDirectory } from './directory.mjs';
export { LoopFiles, LoopFilePart } from './files.mjs';
const token = /^[A-Za-z0-9_-]{24}$/;
export function route(request) {
  const match = new URL(request.url).pathname.match(/^\/v1\/([A-Za-z0-9_-]{24})\/(host|guest)$/);
  const key = request.headers.get('Authorization')?.replace(/^Bearer /, '');
  if (request.method !== 'GET' || request.headers.get('Upgrade')?.toLowerCase() !== 'websocket' ||
      !match || !key || !token.test(key)) return null;
  return { room: match[1], role: match[2], key };
}
export function packetAllowed(message, attachment, now = Date.now()) {
  if (!(message instanceof ArrayBuffer) || message.byteLength < 1 || message.byteLength > 65536) return false;
  if (now - attachment.window >= 10000) {
    attachment.window = now; attachment.bytes = 0; attachment.count = 0;
  }
  attachment.bytes += message.byteLength;
  attachment.count++;
  return attachment.bytes <= 1024 * 1024 && attachment.count <= 1000;
}
export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname.startsWith('/gifs/v2/')) return gifs(request, env);
    if (new URL(request.url).pathname.startsWith('/v2/directory/')) return env.DIRECTORY.getByName('directory-v1').fetch(request);
    const parsed = route(request);
    if (!parsed) return new Response('Invalid relay request', { status: 400 });
    return env.ROOMS.getByName(parsed.room).fetch(request);
  },
};

export class LoopRoom {
  constructor(ctx) {
    this.ctx = ctx;
    this.keyHash = null;
    // Pin a room's bearer key even after all sockets disconnect or hibernate.
    ctx.blockConcurrencyWhile(async () => {
      this.keyHash = await ctx.storage.get('keyHash') ?? null;
    });
  }
  activeSockets() {
    return this.ctx.getWebSockets().filter(ws =>
      ws.readyState === 1 && !ws.deserializeAttachment()?.retired);
  }
  async fetch(request) {
    const parsed = route(request);
    if (!parsed) return new Response('Invalid relay request', { status: 400 });
    const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(parsed.key)));
    const hash = Array.from(digest, b => b.toString(16).padStart(2, '0')).join('');
    let authorized = false;
    await this.ctx.blockConcurrencyWhile(async () => {
      if (this.keyHash === null) {
        await this.ctx.storage.put('keyHash', hash);
        this.keyHash = hash;
      }
      authorized = this.keyHash === hash;
    });
    if (!authorized) return new Response('Invitation rejected', { status: 403 });
    const existing = this.activeSockets();
    if (existing.length >= 2 || existing.some(ws => ws.deserializeAttachment().role === parsed.role)) {
      return new Response('Invitation role occupied', { status: 409 });
    }
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server);
    const pair = existing.length === 1 ? crypto.randomUUID() : null;
    server.serializeAttachment({ role: parsed.role, pair, window: Date.now(), count: 0, bytes: 0 });
    if (existing.length === 1) {
      const previous = existing[0].deserializeAttachment();
      existing[0].serializeAttachment({ ...previous, pair });
      // No encrypted packet is accepted until both ordered carriers are present.
      server.send('paired');
      existing[0].send('paired');
    }
    return new Response(null, { status: 101, webSocket: client });
  }
  webSocketMessage(ws, message) {
    const attachment = ws.deserializeAttachment();
    const peers = this.activeSockets().filter(peer => peer !== ws &&
      peer.deserializeAttachment()?.pair === attachment?.pair);
    if (attachment?.retired || ws.readyState !== 1) return;
    if (peers.length !== 1 || !packetAllowed(message, attachment)) {
      this.endPair(ws, 1008, 'Invalid packet or relay quota');
      return;
    }
    ws.serializeAttachment(attachment);
    try { peers[0].send(message); } catch { this.endPair(ws, 1011, 'Peer unavailable'); }
  }
  endPair(ws, code, reason) {
    // Close only this generation. Cloudflare can deliver an old close event
    // after a replacement connection has already entered the room.
    const attachment = ws.deserializeAttachment();
    const peers = this.ctx.getWebSockets().filter(peer => peer === ws ||
      (attachment?.pair != null && peer.deserializeAttachment()?.pair === attachment.pair) ||
      (attachment?.pair === undefined && peer.deserializeAttachment()?.pair === undefined));
    for (const peer of peers) {
      const value = peer.deserializeAttachment();
      if (value) peer.serializeAttachment({ ...value, retired: true });
      try { peer.close(code, reason); } catch { /* Already closed. */ }
    }
    try { ws.close(code, reason); } catch { /* Already closed. */ }
  }
  webSocketClose(ws) { this.endPair(ws, 1000, 'Peer disconnected'); }
  webSocketError(ws) { this.endPair(ws, 1011, 'Peer disconnected'); }
}
