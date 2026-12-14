// MIRA chat API: live stream (SSE), send, history, inbox, read state, typing and call signalling.
// Messages live in MongoDB (`messages`); see ../chat.ts.
import { Router } from 'express';
import { moderateText } from '../../../shared/moderation.js';
import { attachStream, channelPeers, chatMode, isOnline, localChannels, localHistory, localMarkRead, localSendDirect, localSendGroup, pushEvent, shareConversation } from '../chat.js';
import { bump, byId, findOne } from '../db/index.js';
import { h, HttpError, requireAuth, type AuthedRequest } from '../util.js';

const router = Router();

function ownChat() {
  if (chatMode() !== 'local') throw new HttpError(409, 'Chat is running on another provider.');
}

const TEXT = 'RC:TxtMsg';
/** `from>to` pairs allowed to exchange call signals, with the time that permission runs out. */
const signalAllowed = new Map<string, number>();
const SIGNAL_ALLOW_MS = 2 * 60 * 1000;
const MAX_CONTENT_BYTES = 64 * 1024;

router.get('/chat/stream', requireAuth, (req, res) => {
  const uid = (req as AuthedRequest).uid;
  if (chatMode() !== 'local') return res.status(409).json({ error: 'Chat is running on another provider.' });
  res.set({ 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache, no-transform', Connection: 'keep-alive', 'X-Accel-Buffering': 'no' });
  res.flushHeaders();
  res.write(`event: ready\ndata: ${JSON.stringify({ userId: uid })}\n\n`);
  attachStream(uid, res);
  const ping = setInterval(() => res.write(': ping\n\n'), 25000);
  res.on('close', () => clearInterval(ping));
});

router.post(
  '/chat/send',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    const { channelType, targetId, type, metadata } = req.body ?? {};
    let content = req.body?.content ?? {};
    if (typeof targetId !== 'string' || !targetId || typeof type !== 'string' || !type) throw new HttpError(400, 'targetId and type are required.');
    if (JSON.stringify(content).length > MAX_CONTENT_BYTES) throw new HttpError(413, 'That message is too long.');
    // Moderation (shared/moderation.ts): an abusive text is not stored or delivered; a milder word is masked.
    let masked = false;
    if (type === TEXT && typeof content?.content === 'string') {
      const verdict = moderateText(content.content);
      if (verdict.action === 'block') return res.status(422).json({ error: 'This message was not delivered.', blocked: true });
      if (verdict.action === 'mask') {
        content = { ...content, content: verdict.text };
        masked = true;
      }
    }
    let messageId: string;
    if (channelType === 'group') {
      const conv = await findOne('conversations', { channel_id: targetId });
      if (!conv?.user_ids?.includes(req.uid)) throw new HttpError(403, 'You are not in this chat.');
      messageId = await localSendGroup(targetId, req.uid, type, content, undefined, metadata);
    } else if (channelType === 'direct') {
      messageId = await localSendDirect(req.uid, targetId, type, content, metadata);
    } else {
      throw new HttpError(400, 'channelType must be direct or group.');
    }
    void bump('messages');
    res.json({ id: messageId, sentAt: Date.now(), masked, content });
  }),
);

router.get(
  '/chat/history',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    const channelType = String(req.query.channelType || 'direct');
    const targetId = String(req.query.targetId || '');
    if (!targetId) throw new HttpError(400, 'targetId is required.');
    if (channelType === 'group') {
      const conv = await findOne('conversations', { channel_id: targetId });
      if (!conv?.user_ids?.includes(req.uid) && conv?.agent_user_id !== req.uid) throw new HttpError(403, 'You are not in this chat.');
    }
    const before = Number(req.query.before) > 0 ? Number(req.query.before) : Date.now() + 1;
    const limit = Number(req.query.limit) > 0 ? Number(req.query.limit) : 40;
    // System notices are stored as direct rows from mira_updates.
    const messages = await localHistory(req.uid, channelType === 'group' ? 'group' : 'direct', targetId, before, limit);
    res.json({ messages });
  }),
);

/** The inbox: every channel of the caller with its latest message and unread count. */
router.get(
  '/chat/channels',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    res.json({ channels: await localChannels(req.uid) });
  }),
);

router.post(
  '/chat/read',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    const { channelType, targetId } = req.body ?? {};
    if (typeof targetId !== 'string' || !targetId) throw new HttpError(400, 'targetId is required.');
    await localMarkRead(req.uid, channelType === 'group' ? 'group' : channelType === 'system' ? 'system' : 'direct', targetId);
    res.json({ ok: true });
  }),
);

router.post(
  '/chat/typing',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    const { channelType, targetId, typingType } = req.body ?? {};
    if (typeof targetId !== 'string' || !targetId) throw new HttpError(400, 'targetId is required.');
    const kind = channelType === 'group' ? 'group' : 'direct';
    const peers = await channelPeers(req.uid, kind, targetId);
    // A reader sees a direct channel under the sender's id, a group under the group's id.
    pushEvent(peers, 'typing', { channelType: kind, targetId: kind === 'group' ? targetId : req.uid, userId: req.uid, typingType: typeof typingType === 'string' ? typingType : TEXT });
    res.json({ ok: true });
  }),
);

/**
 * Call signalling for MIRA's own voice / video calls (WebRTC, peer to peer): relays one small JSON message
 * (ring, accept, offer / answer, ICE candidate, hang-up) to the other person's open apps. Media never touches the server.
 */
router.post(
  '/chat/signal',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    ownChat();
    const { to, data } = req.body ?? {};
    if (typeof to !== 'string' || !to || to === req.uid || !data || typeof data !== 'object') throw new HttpError(400, 'to and data are required.');
    if (JSON.stringify(data).length > 32 * 1024) throw new HttpError(413, 'Signal too large.');
    // A call is dozens of signals (ring repeats, ICE candidates): the check runs once per pair, then is remembered
    // for a short while. Someone who was just signalled may always answer (e.g. an owner replying to a Trade Desk agent).
    const now = Date.now();
    if ((signalAllowed.get(`${req.uid}>${to}`) ?? 0) < now) {
      const me = await byId<{ role?: string }>('users', req.uid);
      if (me?.role !== 'agent' && me?.role !== 'supervisor' && !(await shareConversation(req.uid, to))) throw new HttpError(403, 'You can only call someone you are chatting with.');
    }
    if (signalAllowed.size > 5000) for (const [k, until] of signalAllowed) if (until < now) signalAllowed.delete(k);
    signalAllowed.set(`${req.uid}>${to}`, now + SIGNAL_ALLOW_MS);
    signalAllowed.set(`${to}>${req.uid}`, now + SIGNAL_ALLOW_MS);
    const online = isOnline(to);
    pushEvent([to], 'call', { from: req.uid, data, at: Date.now() });
    res.json({ ok: true, online });
  }),
);

/**
 * STUN / TURN servers for the browsers' peer connections. STUN (free, public) is enough on most Wi-Fi / home networks;
 * two phones on restrictive mobile networks need a TURN relay, set with TURN_URLS / TURN_USERNAME / TURN_CREDENTIAL.
 */
router.get('/chat/ice', requireAuth, (_req, res) => {
  const iceServers: { urls: string[]; username?: string; credential?: string }[] = [{ urls: ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'] }];
  const turnUrls = (process.env.TURN_URLS || '').split(',').map((u) => u.trim()).filter(Boolean);
  const username = (process.env.TURN_USERNAME || '').trim();
  const credential = (process.env.TURN_CREDENTIAL || '').trim();
  if (turnUrls.length && username && credential) iceServers.push({ urls: turnUrls, username, credential });
  res.set('Cache-Control', 'no-store').json({ iceServers });
});

export default router;
