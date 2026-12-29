import { test } from 'node:test';
import assert from 'node:assert/strict';
import { route, packetAllowed, LoopRoom } from './worker.mjs';
const room = 'a'.repeat(24), key = 'b'.repeat(24);
test('REGRESSION: a delayed old close cannot disconnect a replacement pair', () => {
  const socket = pair => ({
    readyState: 1, attachment: { pair, role: 'host', window: Date.now(), count: 0, bytes: 0 },
    deserializeAttachment() { return this.attachment; },
    serializeAttachment(value) { this.attachment = value; },
    close() { this.closed = true; this.readyState = 2; },
  });
  const old = socket('old'), a = socket('new'), b = socket('new');
  old.readyState = 3;
  const object = new LoopRoom({ getWebSockets: () => [a, b], blockConcurrencyWhile() {} });
  object.webSocketClose(old);
  assert.equal(a.closed, undefined);
  assert.equal(b.closed, undefined);
  object.webSocketClose(a);
  assert.equal(b.closed, true);
});
test('SIMULATION: rejects invalid routes, missing key, duplicate roles and non-upgrades', () => {
  const request = (path, headers = {}) => new Request(`https://relay.example${path}`, { headers });
  assert.equal(route(request('/')), null);
  assert.equal(route(request(`/v1/${room}/host`, { Upgrade: 'websocket' })), null);
  assert.deepEqual(route(request(`/v1/${room}/host`, { Upgrade: 'websocket', Authorization: `Bearer ${key}` })), { room, key, role: 'host' });
  assert.equal(route(request(`/v1/${room}/other`, { Upgrade: 'websocket', Authorization: `Bearer ${key}` })), null);
});
test('SIMULATION: bounds binary packets and rate, resets after ten seconds', () => {
  const attachment = { window: 1000, count: 0, bytes: 0 };
  assert.equal(packetAllowed('plaintext', attachment, 1000), false);
  assert.equal(packetAllowed(new ArrayBuffer(0), attachment, 1000), false);
  assert.equal(packetAllowed(new ArrayBuffer(65537), attachment, 1000), false);
  for (let i = 0; i < 16; i++) assert.equal(packetAllowed(new ArrayBuffer(65536), attachment, 1000), true);
  assert.equal(packetAllowed(new ArrayBuffer(1), attachment, 1000), false);
  assert.equal(packetAllowed(new ArrayBuffer(1), attachment, 11000), true);
});
test('SIMULATION: forwards bytes unchanged, closes both sockets on malformed input/disconnect', () => {
  const a = { readyState: 1, deserializeAttachment: () => ({ window: Date.now(), count: 0, bytes: 0 }), serializeAttachment() {}, close() { this.closed = true; } };
  const b = { readyState: 1, deserializeAttachment: () => ({}), serializeAttachment() {}, send(bytes) { this.bytes = bytes; }, close() { this.closed = true; } };
  const ctx = { getWebSockets: () => [a, b], blockConcurrencyWhile() {} };
  const object = new LoopRoom(ctx), bytes = new ArrayBuffer(20);
  object.webSocketMessage(a, bytes);
  assert.equal(b.bytes, bytes);
  object.webSocketMessage(a, 'plaintext');
  assert.equal(a.closed, true); assert.equal(b.closed, true);
});
test('SIMULATION: pinned invitation rejects replacement keys and occupied roles', async () => {
  const stored = new Map();
  const ctx = { getWebSockets: () => [{ readyState: 1, deserializeAttachment: () => ({ role: 'host' }) }],
    storage: { async get(k) { return stored.get(k); }, async put(k, v) { stored.set(k, v); } },
    blockConcurrencyWhile(action) { return action(); } };
  const object = new LoopRoom(ctx);
  await new Promise(resolve => setImmediate(resolve));
  const request = k => new Request(`https://relay.example/v1/${room}/host`, { headers: { Upgrade: 'websocket', Authorization: `Bearer ${k}` } });
  assert.equal((await object.fetch(request(key))).status, 409);
  assert.equal((await object.fetch(request('c'.repeat(24)))).status, 403);
  assert.ok(stored.get('keyHash')); assert.notEqual(stored.get('keyHash'), key);
  // Exercise the actual fetch/pair branch with runtime API doubles. Attachments
  // must be set after acceptWebSocket, matching the official runtime example.
  const originalPair = globalThis.WebSocketPair, originalResponse = globalThis.Response;
  const sockets = [];
  class SocketDouble {
    readyState = 1;
    accepted = false;
    messages = [];
    serializeAttachment(value) { assert.ok(this.accepted); this.attachment = value; }
    deserializeAttachment() { return this.attachment; }
    send(message) { this.messages.push(message); }
  }
  ctx.getWebSockets = () => [...sockets];
  ctx.acceptWebSocket = socket => { socket.accepted = true; sockets.push(socket); };
  globalThis.WebSocketPair = class { constructor() { return { 0: new SocketDouble(), 1: new SocketDouble() }; } };
  globalThis.Response = class { constructor(body, options) { this.status = options.status; this.webSocket = options.webSocket; } };
  try {
    assert.equal((await object.fetch(request(key))).status, 101);
    const guest = new Request(`https://relay.example/v1/${room}/guest`, { headers: { Upgrade: 'websocket', Authorization: `Bearer ${key}` } });
    assert.equal((await object.fetch(guest)).status, 101);
    assert.deepEqual(sockets.map(socket => socket.deserializeAttachment().role), ['host', 'guest']);
    assert.deepEqual(sockets.map(socket => socket.messages), [['paired'], ['paired']]);
    assert.equal((await object.fetch(request(key))).status, 409);
  } finally {
    globalThis.WebSocketPair = originalPair; globalThis.Response = originalResponse;
  }
});
