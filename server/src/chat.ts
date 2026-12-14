// Chat delivery layer. MIRA's own chat: every message is one document in MongoDB (`messages`), delivered live over
// Server-Sent Events, with one small row per user and channel (`chat_channels`) for the inbox and unread counts.
import type { Response } from 'express';
import { BOT } from './config.js';
import { col, insert, find, findOne } from './db/index.js';
import { id, now } from './util.js';

/** Always MIRA's own chat; kept as a function for callers and /api/health. */
export const chatMode = () => 'local' as const;

// ── Live delivery (SSE) ────────────────────────────────────────────────────
const streams = new Map<string, Set<Response>>();

export function attachStream(userId: string, res: Response) {
  if (!streams.has(userId)) streams.set(userId, new Set());
  streams.get(userId)!.add(res);
  res.on('close', () => streams.get(userId)?.delete(res));
}

/** True while the user has at least one open app (tab, phone) connected to this server. */
export const isOnline = (userId: string) => (streams.get(userId)?.size ?? 0) > 0;

function push(userId: string, event: string, data: unknown) {
  for (const res of streams.get(userId) || []) res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
}

export interface WireMessage {
  id: string;
  channelType: 'direct' | 'group' | 'system';
  targetId: string; // from the receiver's point of view
  senderId: string;
  type: string;
  content: any;
  metadata?: Record<string, string>;
  sentAt: number;
}

const directKey = (a: string, b: string) => `d:${[a, b].sort().join('|')}`;
const BOT_IDS = new Set<string>(Object.values(BOT));
/** Message types that do not raise the unread badge (Mira's private tips). */
const UNCOUNTED = new Set(['CC:Hint']);

async function store(row: {
  key: string; channelType: string; groupId?: string; sender: string; receiver?: string; directed?: string[]; type: string; content: unknown; metadata?: Record<string, string>;
}) {
  const msg = { id: id('m', 14), sent_at: now() };
  await insert('messages', {
    id: msg.id, channel_key: row.key, channel_type: row.channelType, group_id: row.groupId ?? null, sender_id: row.sender,
    receiver_id: row.receiver ?? null, directed: row.directed?.length ? row.directed : null, type: row.type,
    content: row.content, metadata: row.metadata ?? null, sent_at: msg.sent_at,
  });
  return msg;
}

/** Updates each reader's inbox row for a channel: newest message, and one more unread for everyone but the sender. */
async function touchChannels(rows: { userId: string; wire: WireMessage }[]) {
  const ops = rows
    .filter((r) => !BOT_IDS.has(r.userId))
    .map((r) => {
      const w = r.wire;
      const unread = w.senderId !== r.userId && !UNCOUNTED.has(w.type) ? 1 : 0;
      return {
        updateOne: {
          filter: { _id: `${r.userId}|${w.channelType}:${w.targetId}` } as any,
          update: {
            $set: { user_id: r.userId, channel_type: w.channelType, target_id: w.targetId, last: w, last_at: w.sentAt },
            $inc: { unread },
          },
          upsert: true,
        },
      };
    });
  if (!ops.length) return;
  try {
    await col('chat_channels').bulkWrite(ops, { ordered: false });
  } catch (err) {
    console.warn('[chat] inbox update failed', (err as Error).message);
  }
}

export async function localSendDirect(from: string, to: string, type: string, content: any, metadata?: Record<string, string>, channelType: 'direct' | 'system' = 'direct') {
  const m = await store({ key: directKey(from, to), channelType, sender: from, receiver: to, type, content, metadata });
  const base = { id: m.id, channelType, senderId: from, type, content, metadata, sentAt: m.sent_at };
  const toWire = { ...base, targetId: from } satisfies WireMessage;
  const fromWire = { ...base, targetId: to } satisfies WireMessage;
  await touchChannels([{ userId: to, wire: toWire }, { userId: from, wire: fromWire }]);
  push(to, 'message', toWire);
  if (from !== to) push(from, 'message', fromWire);
  return m.id;
}

export async function localSendGroup(groupId: string, from: string, type: string, content: any, directed?: string[], metadata?: Record<string, string>) {
  const m = await store({ key: `g:${groupId}`, channelType: 'group', groupId, sender: from, directed, type, content, metadata });
  const conv = await findOne('conversations', { channel_id: groupId });
  const members: string[] = conv?.user_ids ?? [];
  const recipients = directed?.length ? [...new Set([...directed, from])] : [...new Set([...members, from])];
  const wire = { id: m.id, channelType: 'group', targetId: groupId, senderId: from, type, content, metadata, sentAt: m.sent_at } satisfies WireMessage;
  await touchChannels(recipients.map((userId) => ({ userId, wire })));
  for (const u of recipients) push(u, 'message', wire);
  return m.id;
}

export async function localHistory(userId: string, channelType: string, targetId: string, before = Date.now(), limit = 40): Promise<WireMessage[]> {
  const key = channelType === 'group' ? `g:${targetId}` : directKey(userId, targetId);
  // Targeted messages (Mira's private tips) are stored once and filtered by reader in the query itself.
  const rows = await find(
    'messages',
    { channel_key: key, sent_at: { $lt: before }, $or: [{ directed: null }, { directed: userId }, { sender_id: userId }] },
    { sort: { sent_at: -1 }, limit: Math.min(Math.max(limit, 1), 100) },
  );
  return rows
    .reverse()
    .map((r) => ({
      id: r.id,
      channelType: r.channel_type,
      targetId: channelType === 'group' ? targetId : r.sender_id === userId ? r.receiver_id : r.sender_id,
      senderId: r.sender_id,
      type: r.type,
      content: r.content,
      metadata: r.metadata ?? undefined,
      sentAt: r.sent_at,
    }));
}

export interface ChannelRow { channelType: WireMessage['channelType']; targetId: string; latest: WireMessage | null; unread: number; updatedAt: number }

/** The user's channels, newest first, with the latest message and unread count (the inbox). */
export async function localChannels(userId: string, limit = 100): Promise<ChannelRow[]> {
  const rows = await find('chat_channels', { user_id: userId }, { sort: { last_at: -1 }, limit });
  return rows.map((r) => ({ channelType: r.channel_type, targetId: r.target_id, latest: r.last ?? null, unread: Math.max(0, r.unread ?? 0), updatedAt: r.last_at ?? 0 }));
}

export async function localMarkRead(userId: string, channelType: string, targetId: string) {
  await col('chat_channels').updateOne({ _id: `${userId}|${channelType}:${targetId}` } as any, { $set: { unread: 0, read_at: now() } });
}

/** Who else is in a channel with this user (for typing notices). */
export async function channelPeers(userId: string, channelType: string, targetId: string): Promise<string[]> {
  if (channelType !== 'group') return BOT_IDS.has(targetId) ? [] : [targetId];
  const conv = await findOne('conversations', { channel_id: targetId }, { projection: { user_ids: 1 } });
  const members: string[] = conv?.user_ids ?? [];
  return members.includes(userId) ? members.filter((u) => u !== userId) : [];
}

/** True when two users share a conversation (deal, support or goods), so one may ring the other. */
export async function shareConversation(a: string, b: string) {
  return !!(await findOne('conversations', { user_ids: { $all: [a, b] } }, { projection: { _id: 1 } }));
}

export function pushEvent(userIds: string[], event: string, data: unknown) {
  for (const u of userIds) push(u, event, data);
}

// ── Public API used by the rest of the server ──────────────────────────────
export const chat = {
  /** Direct message from `from` to each user in `to` (e.g. Mira → user). */
  async direct(from: string, to: string[], type: string, content: any, opts: { push?: string; metadata?: Record<string, string> } = {}) {
    for (const t of to) await localSendDirect(from, t, type, content, opts.metadata);
  },

  /** Group message; `onlyTo` turns it into a targeted message seen only by those members. */
  async group(groupId: string, from: string, type: string, content: any, opts: { onlyTo?: string[]; push?: string } = {}) {
    await localSendGroup(groupId, from, type, content, opts.onlyTo);
  },

  /** "MIRA Updates" system notices (order, payment, dispatch). */
  async system(to: string[], text: string) {
    for (const t of to) await localSendDirect(BOT.updates, t, 'RC:TxtMsg', { content: text }, undefined, 'system');
  },

  /** Mira's longer answers. */
  async stream(from: string, to: string, text: string) {
    await localSendDirect(from, to, 'RC:TxtMsg', { content: text });
  },

  /** Group membership lives in `conversations.user_ids`; nothing to create elsewhere. */
  async createGroup(_groupId: string, _name: string, _owner: string, _members: string[]) {},
  async joinGroup(_groupId: string, _userIds: string[]) {},
};
