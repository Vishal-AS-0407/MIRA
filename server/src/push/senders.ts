// Push senders for incoming calls when the callee's app is closed: FCM HTTP v1 for Android (a high-priority data
// message the app turns into a full-screen call screen) and APNs VoIP pushes for iOS (PushKit → CallKit).
// Both are off until their credentials are set (server/.env); without them a push is only logged.
//   FCM_SERVICE_ACCOUNT  the Firebase service-account JSON (or the same JSON base64-encoded)
//   APNS_KEY             the .p8 key text (newlines may be written as \n), APNS_KEY_ID, APNS_TEAM_ID,
//   APNS_BUNDLE_ID       the app's bundle id (the VoIP topic is "<bundle>.voip"); APNS_PRODUCTION=1 for App Store builds
import { createHash, createSign, sign as cryptoSign } from 'node:crypto';
import { connect } from 'node:http2';

/** What the phone needs to show an incoming call (or take one away). */
export interface CallPush {
  type: 'call' | 'call_cancel';
  callId: string;
  /** The call as a UUID: CallKit (iOS) and the Android call screen key calls by it; see [callUuid]. */
  uuid: string;
  conversationId: string;
  media: 'audio' | 'video';
  fromName: string;
  fromUserId: string;
  /** For call_cancel: answered elsewhere, or the caller gave up. */
  reason?: 'answered' | 'ended';
}

export interface Device {
  token: string;
  platform: 'android' | 'ios';
  kind: 'fcm' | 'voip';
}

/** Sent; or the token is dead and should be forgotten; or a passing failure. */
export type SendResult = 'sent' | 'gone' | 'failed';

export interface PushSender {
  readonly name: string;
  handles(d: Device): boolean;
  send(d: Device, p: CallPush): Promise<SendResult>;
}

const b64url = (b: Buffer | string) => Buffer.from(b).toString('base64url');

/** A stable UUID for a call id (CallKit needs one). */
export function callUuid(callId: string): string {
  const h = createHash('md5').update(`call:${callId}`).digest('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20, 32)}`;
}

// ── FCM (Android) ───────────────────────────────────────────────────────────

export interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
  token_uri?: string;
}

export function parseServiceAccount(raw: string | undefined): ServiceAccount | null {
  if (!raw?.trim()) return null;
  const text = raw.trim().startsWith('{') ? raw : Buffer.from(raw, 'base64').toString('utf8');
  try {
    const j = JSON.parse(text) as ServiceAccount;
    return j.project_id && j.client_email && j.private_key ? j : null;
  } catch {
    return null;
  }
}

/** The signed assertion Google's token endpoint swaps for an access token (RS256 JWT). */
export function googleAssertion(sa: ServiceAccount, nowSec = Math.floor(Date.now() / 1000)): string {
  const header = b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claims = b64url(
    JSON.stringify({
      iss: sa.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: sa.token_uri ?? 'https://oauth2.googleapis.com/token',
      iat: nowSec,
      exp: nowSec + 3600,
    }),
  );
  const signature = createSign('RSA-SHA256').update(`${header}.${claims}`).sign(sa.private_key);
  return `${header}.${claims}.${b64url(signature)}`;
}

/** The FCM v1 message: data only (the app draws the call screen), high priority, useless after 30 s. */
export function fcmMessage(token: string, p: CallPush) {
  const data: Record<string, string> = { type: p.type, callId: p.callId, uuid: p.uuid, conversationId: p.conversationId, media: p.media, fromName: p.fromName, fromUserId: p.fromUserId };
  if (p.reason) data.reason = p.reason;
  return { message: { token, data, android: { priority: 'HIGH', ttl: '30s' } } };
}

export class FcmSender implements PushSender {
  readonly name = 'fcm';
  private access: { token: string; until: number } | null = null;
  constructor(private readonly sa: ServiceAccount, private readonly http: typeof fetch = fetch) {}

  handles(d: Device) {
    return d.kind === 'fcm';
  }

  private async accessToken(): Promise<string> {
    if (this.access && this.access.until > Date.now()) return this.access.token;
    const r = await this.http(this.sa.token_uri ?? 'https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: googleAssertion(this.sa) }),
    });
    const j = (await r.json().catch(() => ({}))) as { access_token?: string; expires_in?: number };
    if (!r.ok || !j.access_token) throw new Error(`FCM auth failed (${r.status})`);
    this.access = { token: j.access_token, until: Date.now() + Math.max(60, (j.expires_in ?? 3600) - 300) * 1000 };
    return j.access_token;
  }

  async send(d: Device, p: CallPush): Promise<SendResult> {
    try {
      const r = await this.http(`https://fcm.googleapis.com/v1/projects/${this.sa.project_id}/messages:send`, {
        method: 'POST',
        headers: { authorization: `Bearer ${await this.accessToken()}`, 'content-type': 'application/json' },
        body: JSON.stringify(fcmMessage(d.token, p)),
      });
      if (r.ok) return 'sent';
      const body = await r.text();
      // UNREGISTERED (404) or a malformed token (400 INVALID_ARGUMENT): the app was removed or the token rotated.
      if (r.status === 404 || (r.status === 400 && /INVALID_ARGUMENT|registration token/i.test(body))) return 'gone';
      console.warn(`[push] fcm ${r.status}: ${body.slice(0, 200)}`);
      return 'failed';
    } catch (err) {
      console.warn('[push] fcm failed:', (err as Error).message);
      return 'failed';
    }
  }
}

// ── APNs VoIP (iOS) ─────────────────────────────────────────────────────────

export interface ApnsConfig {
  key: string;
  keyId: string;
  teamId: string;
  bundleId: string;
  production: boolean;
}

/** The provider token APNs accepts for an hour (ES256 JWT, raw r||s signature). */
export function apnsJwt(c: ApnsConfig, nowSec = Math.floor(Date.now() / 1000)): string {
  const header = b64url(JSON.stringify({ alg: 'ES256', kid: c.keyId }));
  const claims = b64url(JSON.stringify({ iss: c.teamId, iat: nowSec }));
  const signature = cryptoSign('sha256', Buffer.from(`${header}.${claims}`), { key: c.key, dsaEncoding: 'ieee-p1363' });
  return `${header}.${claims}.${b64url(signature)}`;
}

/** The VoIP push body the iOS app reads in its PushKit handler (AppDelegate) to report the call to CallKit. */
export function apnsPayload(p: CallPush) {
  return { aps: {}, ...p };
}

export class ApnsSender implements PushSender {
  readonly name = 'apns';
  private jwt: { token: string; until: number } | null = null;
  constructor(private readonly c: ApnsConfig) {}

  handles(d: Device) {
    return d.kind === 'voip' && d.platform === 'ios';
  }

  private bearer() {
    if (!this.jwt || this.jwt.until < Date.now()) this.jwt = { token: apnsJwt(this.c), until: Date.now() + 50 * 60_000 };
    return this.jwt.token;
  }

  send(d: Device, p: CallPush): Promise<SendResult> {
    const host = this.c.production ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com';
    return new Promise((resolve) => {
      const session = connect(host);
      const done = (r: SendResult) => {
        session.close();
        resolve(r);
      };
      session.on('error', (err) => {
        console.warn('[push] apns failed:', err.message);
        done('failed');
      });
      const req = session.request({
        ':method': 'POST',
        ':path': `/3/device/${d.token}`,
        authorization: `bearer ${this.bearer()}`,
        'apns-topic': `${this.c.bundleId}.voip`,
        'apns-push-type': 'voip',
        'apns-priority': '10',
        'apns-expiration': String(Math.floor(Date.now() / 1000) + 30),
        'content-type': 'application/json',
      });
      let status = 0;
      let body = '';
      req.on('response', (h) => (status = Number(h[':status'])));
      req.on('data', (chunk) => (body += chunk));
      req.on('end', () => {
        if (status === 200) return done('sent');
        // 410 Unregistered, 400 BadDeviceToken / DeviceTokenNotForTopic: forget the token.
        if (status === 410 || (status === 400 && /BadDeviceToken|DeviceTokenNotForTopic/.test(body))) return done('gone');
        console.warn(`[push] apns ${status}: ${body.slice(0, 200)}`);
        done('failed');
      });
      req.on('error', () => done('failed'));
      req.end(JSON.stringify(apnsPayload(p)));
    });
  }
}

// ── Configuration ───────────────────────────────────────────────────────────

export function sendersFromEnv(env: NodeJS.ProcessEnv = process.env): PushSender[] {
  const out: PushSender[] = [];
  const sa = parseServiceAccount(env.FCM_SERVICE_ACCOUNT);
  if (sa) out.push(new FcmSender(sa));
  if (env.APNS_KEY && env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_BUNDLE_ID) {
    out.push(new ApnsSender({ key: env.APNS_KEY.replace(/\\n/g, '\n'), keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID, bundleId: env.APNS_BUNDLE_ID, production: env.APNS_PRODUCTION === '1' }));
  }
  return out;
}
