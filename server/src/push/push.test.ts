import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createVerify, generateKeyPairSync, verify } from 'node:crypto';
import { pushToUser, ringLimiter, type DeviceStore } from './calls.js';
import { apnsJwt, apnsPayload, callUuid, fcmMessage, googleAssertion, parseServiceAccount, sendersFromEnv, type CallPush, type Device, type PushSender } from './senders.js';

const push: CallPush = { type: 'call', callId: 'c1', uuid: callUuid('c1'), conversationId: 'deal_1', media: 'video', fromName: 'Amit Hosiery', fromUserId: 'u_amit' };
const part = (jwt: string, i: number) => JSON.parse(Buffer.from(jwt.split('.')[i], 'base64url').toString());

test('FCM: a data-only, high-priority message that expires in 30 s; values are strings', () => {
  const m = fcmMessage('tok', { ...push, type: 'call_cancel', reason: 'answered' });
  assert.equal(m.message.token, 'tok');
  assert.deepEqual(m.message.android, { priority: 'HIGH', ttl: '30s' });
  assert.deepEqual(m.message.data, { type: 'call_cancel', callId: 'c1', uuid: callUuid('c1'), conversationId: 'deal_1', media: 'video', fromName: 'Amit Hosiery', fromUserId: 'u_amit', reason: 'answered' });
  assert.equal('notification' in m.message, false); // the app draws the call screen itself
});

test('FCM: the service-account assertion is an RS256 JWT for the messaging scope, verifiable with its key', () => {
  const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const sa = { project_id: 'p', client_email: 'svc@p.iam.gserviceaccount.com', private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }).toString() };
  const jwt = googleAssertion(sa, 1000);
  assert.deepEqual(part(jwt, 0), { alg: 'RS256', typ: 'JWT' });
  assert.deepEqual(part(jwt, 1), { iss: sa.client_email, scope: 'https://www.googleapis.com/auth/firebase.messaging', aud: 'https://oauth2.googleapis.com/token', iat: 1000, exp: 4600 });
  const [h, c, s] = jwt.split('.');
  assert.equal(createVerify('RSA-SHA256').update(`${h}.${c}`).verify(publicKey, Buffer.from(s, 'base64url')), true);
  // The env value may be the JSON or the JSON base64-encoded.
  assert.equal(parseServiceAccount(JSON.stringify(sa))?.client_email, sa.client_email);
  assert.equal(parseServiceAccount(Buffer.from(JSON.stringify(sa)).toString('base64'))?.project_id, 'p');
  assert.equal(parseServiceAccount('{"nope":1}'), null);
});

test('APNs: an ES256 provider token (raw r||s signature) and a VoIP body carrying the call', () => {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const cfg = { key: privateKey.export({ type: 'pkcs8', format: 'pem' }).toString(), keyId: 'KID1234567', teamId: 'TEAM123456', bundleId: 'ai.mira.app', production: false };
  const jwt = apnsJwt(cfg, 2000);
  assert.deepEqual(part(jwt, 0), { alg: 'ES256', kid: 'KID1234567' });
  assert.deepEqual(part(jwt, 1), { iss: 'TEAM123456', iat: 2000 });
  const [h, c, s] = jwt.split('.');
  assert.equal(Buffer.from(s, 'base64url').length, 64);
  assert.equal(verify('sha256', Buffer.from(`${h}.${c}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(s, 'base64url')), true);
  assert.deepEqual(apnsPayload(push), { aps: {}, ...push });
});

test('senders come from the environment and stay off without credentials', () => {
  assert.deepEqual(sendersFromEnv({}), []);
  const { privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const s = sendersFromEnv({ APNS_KEY: privateKey.export({ type: 'pkcs8', format: 'pem' }).toString().replace(/\n/g, '\\n'), APNS_KEY_ID: 'k', APNS_TEAM_ID: 't', APNS_BUNDLE_ID: 'b' });
  assert.deepEqual(s.map((x) => x.name), ['apns']);
});

test('pushToUser: each device goes to the sender for its kind; dead tokens are forgotten', async () => {
  const devices: Device[] = [
    { token: 'android-ok', platform: 'android', kind: 'fcm' },
    { token: 'android-gone', platform: 'android', kind: 'fcm' },
    { token: 'ios-voip', platform: 'ios', kind: 'voip' },
  ];
  const forgotten: string[] = [];
  const store: DeviceStore = { forUser: async () => devices, forget: async (t) => void forgotten.push(t) };
  const sent: string[] = [];
  const fcm: PushSender = { name: 'fcm', handles: (d) => d.kind === 'fcm', send: async (d) => (sent.push(d.token), d.token.endsWith('gone') ? 'gone' : 'sent') };
  // No APNs sender configured: the iOS device is skipped, not failed.
  const r = await pushToUser('u_lakshmi', push, [fcm], store);
  assert.deepEqual(sent, ['android-ok', 'android-gone']);
  assert.deepEqual(r.map((x) => x.result), ['sent', 'gone']);
  assert.deepEqual(forgotten, ['android-gone']);
  assert.deepEqual(await pushToUser('u_lakshmi', push, [], store), []);
});

test('callUuid: a stable, well-formed UUID per call id', () => {
  assert.match(callUuid('2128034052349030401'), /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
  assert.equal(callUuid('42'), callUuid('42'));
  assert.notEqual(callUuid('42'), callUuid('43'));
});

test('no cancel pushes to iOS VoIP tokens (iOS must show a call for every VoIP push)', async () => {
  const devices: Device[] = [{ token: 'a', platform: 'android', kind: 'fcm' }, { token: 'i', platform: 'ios', kind: 'voip' }];
  const sent: string[] = [];
  const any: PushSender = { name: 'any', handles: () => true, send: async (d) => (sent.push(d.token), 'sent') };
  await pushToUser('u', { ...push, type: 'call_cancel', reason: 'answered' }, [any], { forUser: async () => devices, forget: async () => undefined });
  assert.deepEqual(sent, ['a']);
  sent.length = 0;
  await pushToUser('u', push, [any], { forUser: async () => devices, forget: async () => undefined });
  assert.deepEqual(sent, ['a', 'i']);
});

test('ringLimiter: at most N rings per caller per window', () => {
  const allow = ringLimiter(2, 1000);
  assert.equal(allow('u', 0), true);
  assert.equal(allow('u', 10), true);
  assert.equal(allow('u', 20), false);
  assert.equal(allow('v', 20), true);
  assert.equal(allow('u', 1500), true);
});
