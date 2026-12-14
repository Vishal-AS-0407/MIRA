// Incoming-call pushes. The phone registers its push token (POST /api/devices); when someone starts a call, their
// call layer asks the server to ring the callee's devices (POST /api/calls/ring) and, once the call is answered or
// over, to take the call screen away again (POST /api/calls/cancel). The call itself runs on WebRTC
// (web/src/call/service.ts): a woken phone connects and picks up the ring, which the caller repeats every 2 s.
import { Router } from 'express';
import { z } from 'zod';
import { byId, col } from '../db/index.js';
import { getUser } from '../biz.js';
import { assertMember, getConversation } from '../deals.js';
import { h, HttpError, requireAuth, type AuthedRequest } from '../util.js';
import { callUuid, sendersFromEnv, type CallPush, type Device, type PushSender, type SendResult } from './senders.js';

/** Where device tokens live (a Mongo collection in the app; a map in tests). */
export interface DeviceStore {
  forUser(userId: string): Promise<Device[]>;
  forget(token: string): Promise<void>;
}

const mongoDevices: DeviceStore = {
  forUser: async (userId) => (await col('devices').find({ user_id: userId }).toArray()).map((d: any) => ({ token: d._id, platform: d.platform, kind: d.kind })),
  forget: async (token) => {
    await col('devices').deleteOne({ _id: token } as any);
  },
};

/**
 * Sends [push] to every device of [userId] that a configured sender handles; forgets tokens the service says are
 * dead. Returns what happened per device (for logs and tests). With no senders configured nothing is sent.
 */
export async function pushToUser(userId: string, push: CallPush, senders: PushSender[], store: DeviceStore): Promise<{ token: string; sender: string; result: SendResult }[]> {
  const devices = await store.forUser(userId);
  const out: { token: string; sender: string; result: SendResult }[] = [];
  for (const d of devices) {
    // iOS must show a call for every VoIP push it gets (or it stops delivering them): no cancel pushes there. The
    // CallKit screen times out by itself, and the app ends it if no call arrives after Accept.
    if (push.type === 'call_cancel' && d.kind === 'voip') continue;
    const s = senders.find((x) => x.handles(d));
    if (!s) continue;
    const result = await s.send(d, push);
    if (result === 'gone') await store.forget(d.token);
    out.push({ token: d.token, sender: s.name, result });
  }
  return out;
}

/** At most [limit] rings per caller per minute (a stuck client must not flood someone's phone). */
export function ringLimiter(limit = 10, windowMs = 60_000) {
  const seen = new Map<string, number[]>();
  return (key: string, now = Date.now()) => {
    const recent = (seen.get(key) ?? []).filter((t) => now - t < windowMs);
    if (recent.length >= limit) return false;
    recent.push(now);
    seen.set(key, recent);
    return true;
  };
}

const senders = sendersFromEnv();
const allowRing = ringLimiter();
const router = Router();
console.log(`[push] call pushes: ${senders.length ? senders.map((s) => s.name).join(' + ') : 'off (no FCM / APNs credentials; rings are only logged)'}`);

router.post(
  '/devices',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    const b = z.object({ token: z.string().min(10).max(4096), platform: z.enum(['android', 'ios']), kind: z.enum(['fcm', 'voip']) }).safeParse(req.body);
    if (!b.success) throw new HttpError(400, 'Please check the details and try again.');
    // A token belongs to one app install: re-registering moves it to whoever is signed in now.
    await col('devices').updateOne({ _id: b.data.token } as any, { $set: { user_id: req.uid, platform: b.data.platform, kind: b.data.kind, updated_at: Date.now() } }, { upsert: true });
    res.json({ ok: true });
  }),
);

router.delete(
  '/devices/:token',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    await col('devices').deleteOne({ _id: req.params.token, user_id: req.uid } as any);
    res.json({ ok: true });
  }),
);

const callBody = z.object({
  conversationId: z.string().min(1).max(80),
  toUserId: z.string().min(1).max(80),
  callId: z.string().min(1).max(80),
  media: z.enum(['audio', 'video']).default('audio'),
  reason: z.enum(['answered', 'ended']).optional(),
});

/** Both people must be in the conversation; returns the push for it. */
async function callPush(req: AuthedRequest, type: CallPush['type']): Promise<{ to: string; push: CallPush }> {
  const b = callBody.safeParse(req.body);
  if (!b.success) throw new HttpError(400, 'Please check the details and try again.');
  const [me, callee, conv] = await Promise.all([getUser(req.uid), getUser(b.data.toUserId), getConversation(b.data.conversationId)]);
  assertMember(conv, me);
  assertMember(conv, callee);
  const biz = me.business_id ? await byId<{ name?: string }>('businesses', me.business_id) : null;
  return {
    to: callee.id,
    push: { type, callId: b.data.callId, uuid: callUuid(b.data.callId), conversationId: conv.id, media: b.data.media, fromName: biz?.name || me.name || 'MIRA', fromUserId: me.id, ...(b.data.reason ? { reason: b.data.reason } : {}) },
  };
}

router.post(
  '/calls/ring',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    if (!allowRing(req.uid)) throw new HttpError(429, 'Too many calls. Please wait a minute.');
    const { to, push } = await callPush(req, 'call');
    const sent = await pushToUser(to, push, senders, mongoDevices);
    if (!senders.length) console.info(`[push] (off) would ring ${to} for call ${push.callId} from ${push.fromName}`);
    res.json({ devices: sent.length, sent: sent.filter((s) => s.result === 'sent').length });
  }),
);

router.post(
  '/calls/cancel',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    const { to, push } = await callPush(req, 'call_cancel');
    const sent = await pushToUser(to, push, senders, mongoDevices);
    if (!senders.length) console.info(`[push] (off) would stop ringing ${to} for call ${push.callId} (${push.reason ?? 'ended'})`);
    res.json({ devices: sent.length, sent: sent.filter((s) => s.result === 'sent').length });
  }),
);

export default router;
