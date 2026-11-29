import http from 'node:http';
import {createHash, randomBytes, randomUUID, timingSafeEqual} from 'node:crypto';
import {mkdirSync, readFileSync, writeFileSync, renameSync, createReadStream, existsSync} from 'node:fs';
import {resolve, dirname, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {WebSocketServer, WebSocket} from 'ws';

const hash = value => createHash('sha256').update(String(value)).digest('hex');
const token = () => randomBytes(32).toString('base64url');
const equal = (value, expected) => typeof value === 'string' && typeof expected === 'string'
  && timingSafeEqual(Buffer.from(hash(value), 'hex'), Buffer.from(expected, 'hex'));
const label = value => String(value || 'LinkDesk').replace(/[\x00-\x1f\x7f]/g, '').slice(0, 64);

export function createRelay({adminToken, dataFile, apkFile, clock = Date.now, maxPairs = 8} = {}) {
  if (typeof adminToken !== 'string' || adminToken.length < 32) throw new Error('A strong admin token is required');
  const adminHash = hash(adminToken);
  let pairs = {};
  if (dataFile && existsSync(dataFile)) pairs = JSON.parse(readFileSync(dataFile, 'utf8'));
  const connections = new Map();
  let forwardedBytes = 0;
  const save = () => {
    if (!dataFile) return;
    mkdirSync(dirname(dataFile), {recursive: true, mode: 0o700});
    const temporary = dataFile + '.tmp';
    writeFileSync(temporary, JSON.stringify(pairs), {mode: 0o600});
    renameSync(temporary, dataFile);
  };
  const isAdmin = req => equal(req.headers.authorization?.replace(/^Bearer /, ''), adminHash);
  const reply = (res, status, data) => {
    res.writeHead(status, {'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store'});
    res.end(JSON.stringify(data));
  };
  const body = async req => {
    let size = 0; const chunks = [];
    for await (const chunk of req) {
      size += chunk.length;
      if (size > 4096) throw new Error('body too large');
      chunks.push(chunk);
    }
    const value = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
    if (!value || Array.isArray(value) || typeof value !== 'object') throw new Error('invalid body');
    return value;
  };
  const remove = id => {
    delete pairs[id];
    for (const role of ['mac', 'phone']) connections.get(id + ':' + role)?.close(4003, 'Pair revoked');
    save();
  };
  const server = http.createServer(async (req, res) => {
    try {
      const path = new URL(req.url, 'http://localhost').pathname;
      if (req.method === 'GET' && path === '/healthz') return reply(res, 200, {ok: true, service: 'linkdesk-relay', version: '0.3.0'});
      if (req.method === 'GET' && path === '/downloads/LinkDeskCompanion.apk' && apkFile && existsSync(apkFile)) {
        res.writeHead(200, {'Content-Type': 'application/vnd.android.package-archive', 'Content-Disposition': 'attachment; filename="LinkDeskCompanion.apk"'});
        createReadStream(apkFile).on('error', () => res.destroy()).pipe(res); return;
      }
      // Browser origins are not a pairing authority. Native apps authenticate
      // with explicit, scoped tokens; credentials are never URL parameters.
      if (req.headers.origin) return reply(res, 403, {error: 'Native client required'});
      if (req.method === 'POST' && path === '/v1/pairs') {
        if (!isAdmin(req)) return reply(res, 401, {error: 'Unauthorized'});
        const input = await body(req);
        for (const [id, pair] of Object.entries(pairs)) if (!pair.phoneHash && pair.expires < clock()) remove(id);
        if (Object.keys(pairs).length >= maxPairs) return reply(res, 409, {error: 'Device limit reached'});
        const id = randomUUID(), macToken = token(), ticket = token(), expires = clock() + 180_000;
        pairs[id] = {id, macName: label(input.name), macHash: hash(macToken), ticketHash: hash(ticket), expires, created: clock()};
        save();
        return reply(res, 201, {id, macToken, ticket, expires});
      }
      if (req.method === 'POST' && path === '/v1/claim') {
        const input = await body(req);
        const pair = Object.values(pairs).find(p => !p.phoneHash && p.expires > clock() && equal(input.ticket, p.ticketHash));
        if (!pair) return reply(res, 401, {error: 'Pairing code expired or already used'});
        const phoneToken = token();
        pair.phoneHash = hash(phoneToken); pair.phoneName = label(input.name);
        delete pair.ticketHash;
        save();
        return reply(res, 200, {id: pair.id, phoneToken, macName: pair.macName});
      }
      if (req.method === 'GET' && path === '/v1/pairs') {
        if (!isAdmin(req)) return reply(res, 401, {error: 'Unauthorized'});
        return reply(res, 200, {pairs: Object.values(pairs).map(p => ({id: p.id, phoneName: p.phoneName, claimed: !!p.phoneHash})),
          sockets: connections.size, forwardedBytes, rss: process.memoryUsage().rss});
      }
      const deletion = /^\/v1\/pairs\/([a-f0-9-]{36})$/.exec(path);
      if (req.method === 'DELETE' && deletion) {
        const pair = pairs[deletion[1]], supplied = req.headers.authorization?.replace(/^Bearer /, '');
        if (!isAdmin(req) && !equal(supplied, pair?.macHash) && !equal(supplied, pair?.phoneHash)) return reply(res, 401, {error: 'Unauthorized'});
        remove(deletion[1]); return reply(res, 200, {ok: true});
      }
      return reply(res, 404, {error: 'Not found'});
    } catch { if (!res.headersSent) reply(res, 400, {error: 'Invalid request'}); else res.destroy(); }
  });
  server.maxHeadersCount = 30;
  server.headersTimeout = 10_000;
  server.requestTimeout = 15_000;
  const wss = new WebSocketServer({noServer: true, maxPayload: 1_048_576, perMessageDeflate: false, clientTracking: false});
  const notify = (id, role) => {
    const connection = connections.get(id + ':' + role);
    if (connection?.readyState === WebSocket.OPEN) connection.send(JSON.stringify({type: 'relay.status', online: connections.has(id + ':' + (role === 'mac' ? 'phone' : 'mac'))}));
  };
  server.on('upgrade', (req, socket, head) => {
    const match = /^\/v1\/connect\/([a-f0-9-]{36})\/(mac|phone)$/.exec(req.url || '');
    const pair = match && pairs[match[1]];
    const role = match?.[2];
    const digest = role === 'mac' ? pair?.macHash : pair?.phoneHash;
    if (req.headers.origin || !pair || !equal(req.headers.authorization?.replace(/^Bearer /, ''), digest)) {
      socket.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n'); return;
    }
    wss.handleUpgrade(req, socket, head, ws => {
      const id = pair.id, ownKey = id + ':' + role, otherRole = role === 'mac' ? 'phone' : 'mac';
      connections.get(ownKey)?.close(4001, 'Connection replaced');
      connections.set(ownKey, ws); ws.alive = true;
      ws.on('pong', () => { ws.alive = true; });
      ws.on('error', () => {});
      ws.on('message', (data, binary) => {
        const target = connections.get(id + ':' + otherRole);
        if (target?.readyState !== WebSocket.OPEN) return;
        if (target.bufferedAmount > 1_048_576) { target.close(4008, 'Receiver too slow'); return; }
        // Forward opaque client-encrypted packets. No screen decoding, disk
        // storage, command execution or content logging exists on the relay.
        forwardedBytes += data.length;
        target.send(data, {binary}, error => { if (error) target.terminate(); });
      });
      ws.on('close', () => {
        if (connections.get(ownKey) === ws) { connections.delete(ownKey); notify(id, otherRole); }
      });
      notify(id, role); notify(id, otherRole);
    });
  });
  const heartbeat = setInterval(() => {
    for (const ws of connections.values()) {
      if (!ws.alive) { ws.terminate(); continue; }
      ws.alive = false; ws.ping();
    }
  }, 20_000);
  heartbeat.unref();
  return {server, close: async () => {
    clearInterval(heartbeat);
    for (const ws of connections.values()) ws.terminate();
    await new Promise(resolve => server.close(resolve));
    wss.close();
  }};
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const app = createRelay({adminToken: process.env.LINKDESK_ADMIN_TOKEN, dataFile: process.env.DATA_FILE || '/data/pairs.json',
    apkFile: process.env.APK_FILE || '/public/LinkDeskCompanion.apk'});
  app.server.listen(Number(process.env.PORT || 8080), process.env.HOST || '0.0.0.0', () => console.log('LinkDesk relay ready'));
  for (const signal of ['SIGTERM', 'SIGINT']) process.on(signal, () => app.close().then(() => process.exit(0)));
}
