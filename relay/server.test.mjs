import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {WebSocket} from 'ws';
import {createRelay} from './server.mjs';

test('scoped pairing, single-use tickets, opaque routing and revocation', async t => {
  const directory = mkdtempSync(join(tmpdir(), 'linkdesk-relay-'));
  const admin = 'test-only-admin-'.repeat(4);
  let now = Date.now();
  const app = createRelay({adminToken: admin, dataFile: join(directory, 'pairs.json'), clock: () => now});
  app.server.listen(0, '127.0.0.1'); await once(app.server, 'listening');
  const url = 'http://127.0.0.1:' + app.server.address().port;
  const clients = [];
  t.after(async () => { clients.forEach(x => x.terminate()); await app.close(); rmSync(directory, {recursive: true}); });
  async function request(path, data, token, method = 'POST', extra = {}) {
    const response = await fetch(url + path, {method, headers: {...extra, ...(token ? {Authorization: 'Bearer ' + token} : {})},
      ...(data ? {body: JSON.stringify(data)} : {})});
    return {status: response.status, data: await response.json()};
  }
  assert.equal((await request('/v1/pairs', {})).status, 401);
  assert.equal((await request('/v1/pairs', {}, admin, 'POST', {Origin: 'https://attacker.invalid'})).status, 403);
  const pair = (await request('/v1/pairs', {name: 'Demo Mac'}, admin)).data;
  const claim = await request('/v1/claim', {ticket: pair.ticket, name: 'Demo Android'});
  assert.equal(claim.status, 200);
  assert.equal((await request('/v1/claim', {ticket: pair.ticket})).status, 401);
  const persisted = readFileSync(join(directory, 'pairs.json'), 'utf8');
  for (const secret of [admin, pair.macToken, pair.ticket, claim.data.phoneToken]) assert.ok(!persisted.includes(secret));
  async function socket(role, token) {
    const ws = new WebSocket(url.replace('http:', 'ws:') + '/v1/connect/' + pair.id + '/' + role, {headers: {Authorization: 'Bearer ' + token}});
    clients.push(ws); await once(ws, 'open'); return ws;
  }
  const rejected = new WebSocket(url.replace('http:', 'ws:') + '/v1/connect/' + pair.id + '/phone', {headers: {Authorization: 'Bearer ' + pair.macToken}});
  clients.push(rejected); rejected.on('error', () => {});
  const [rejectedRequest, rejectedResponse] = await once(rejected, 'unexpected-response');
  assert.equal(rejectedResponse.statusCode, 401); rejectedResponse.resume(); rejectedRequest.destroy();
  const mac = await socket('mac', pair.macToken);
  const phone = await socket('phone', claim.data.phoneToken);
  const forwarded = new Promise(resolve => phone.on('message', (bytes, binary) => { if (binary) resolve(bytes); }));
  const packet = Buffer.from([1, 0, 255, 42, 128, 4]); mac.send(packet);
  assert.deepEqual(await forwarded, packet);
  const status = await request('/v1/pairs', null, admin, 'GET');
  assert.equal(status.data.sockets, 2); assert.equal(status.data.forwardedBytes, packet.length);
  const closed = once(phone, 'close');
  assert.equal((await request('/v1/pairs/' + pair.id, null, claim.data.phoneToken, 'DELETE')).status, 200);
  assert.equal((await closed)[0], 4003);
  const expired = (await request('/v1/pairs', {}, admin)).data;
  now += 180_001;
  assert.equal((await request('/v1/claim', {ticket: expired.ticket})).status, 401);
});
