// Single chat facade for the whole web app. MIRA's own chat: the server stores every message in MongoDB and delivers
// it live over Server-Sent Events (GET /api/chat/stream); sending, history, the inbox, read state, typing and call
// signalling are plain REST calls under /api/chat.
import { CC_CALL, CC_CARD, CC_HINT, CC_REPLY, CC_VOICE, type VoicePayload } from '@shared/cards';
import { callSummaryText } from '../call/call.strings';
import { api, getToken } from '../lib/api';
import { useSession } from '../store/session';
import { translateItems, type TranslateRequest } from './translate';

// ── Public types ───────────────────────────────────────────────────────────
export type ChannelKind = 'direct' | 'group' | 'system';
export interface Channel {
  type: ChannelKind;
  targetId: string;
}

export interface ChatMessage {
  id: string;
  channel: Channel;
  senderId: string;
  /** 'RC:TxtMsg' | 'RC:StreamMsg' | 'RC:HQVCMsg' | 'CC:Card' | 'CC:Hint' | 'CC:Reply' | 'CC:Voice' | … */
  type: string;
  /** Normalised: text messages always carry `content.text`; stream messages also `content.complete`. */
  content: any;
  metadata?: Record<string, string>;
  sentAt: number;
  mine: boolean;
  /** Client-side delivery state for optimistic messages. 'blocked' = moderation stopped it (the composer's check or
   *  the server's). */
  status?: 'sending' | 'sent' | 'failed' | 'blocked';
  /** Temporary id of the optimistic copy this message replaces. */
  localId?: string;
}

export interface TypingEvent {
  channel: Channel;
  userId: string;
  typingType: string;
  at: number;
}

/** Moderation stopped one of my messages. */
export interface BlockedEvent {
  messageId: string;
  channel: Channel;
  /** 2 = this app's word list. */
  blockType: number;
}

export type ConnState = 'idle' | 'connecting' | 'connected' | 'disconnected' | 'error';

export interface ChannelSummary {
  channel: Channel;
  latest: ChatMessage | null;
  unread: number;
  updatedAt: number;
}

export const HISTORY_PAGE = 30;
export const MIRA_ID = 'mira';
export const UPDATES_ID = 'mira_updates';
export const DESK_ID = 'trade_desk';
export const TYPING_VOICE = CC_VOICE;

export const channelKey = (c: Channel) => `${c.type}:${c.targetId}`;
export const sameChannel = (a: Channel, b: Channel) => a.type === b.type && a.targetId === b.targetId;
export const miraChannel: Channel = { type: 'direct', targetId: MIRA_ID };
export const updatesChannel: Channel = { type: 'system', targetId: UPDATES_ID };

/** Plain-text preview of any message (inbox rows, notifications). */
export function previewText(m: ChatMessage | null | undefined, labels: { voice: string; card: string } = { voice: 'Voice note', card: 'Card' }): string {
  if (!m) return '';
  const c = m.content ?? {};
  switch (m.type) {
    case 'RC:TxtMsg':
    case 'RC:StreamMsg':
      return String(c.text ?? '');
    case CC_REPLY:
      return String(c.label ?? '');
    case CC_HINT:
      return String(c.text ?? '');
    case CC_VOICE:
      return c.transcript ? `${labels.voice}: ${c.transcript}` : labels.voice;
    case 'RC:HQVCMsg':
      return labels.voice;
    case CC_CALL:
      return callSummaryText(c, useSession.getState().user?.language || 'en');
    case CC_CARD:
      return String(c.text || c.title || (c.kind === 'offer' || c.kind === 'order' ? `${c.title ?? ''}` : '') || labels.card);
    default:
      return String(c.text ?? c.message ?? c.content ?? '');
  }
}

// ── Internal state ─────────────────────────────────────────────────────────
type Listener<T> = (v: T) => void;
const messageListeners = new Set<Listener<ChatMessage>>();
const typingListeners = new Set<Listener<TypingEvent>>();
const statusListeners = new Set<Listener<ConnState>>();
const blockedListeners = new Set<Listener<BlockedEvent>>();
const signalListeners = new Set<Listener<CallSignal>>();
/** Ids of my messages moderation blocked. */
const blockedIds = new Map<string, BlockedEvent>();

/** One call-signalling message relayed by the server (ring, accept, WebRTC offer / answer / candidate, hang-up). */
export interface CallSignal {
  from: string;
  data: Record<string, unknown>;
  at: number;
}

let state: ConnState = 'idle';
let myId = '';
let connectPromise: Promise<void> | null = null;
let connectedToken: string | null = null;
let eventSource: EventSource | null = null;
const typingSentAt = new Map<string, number>();

function setState(s: ConnState) {
  if (s === state) return;
  state = s;
  statusListeners.forEach((fn) => fn(s));
}

function emit(m: ChatMessage) {
  messageListeners.forEach((fn) => {
    try {
      fn(m);
    } catch (err) {
      console.error('[chat] listener failed', err);
    }
  });
}

// ── Normalisation ──────────────────────────────────────────────────────────
function parseMaybeJson(v: unknown): any {
  if (typeof v !== 'string') return v;
  const s = v.trim();
  if (!s.startsWith('{') && !s.startsWith('[')) return v;
  try {
    return JSON.parse(s);
  } catch {
    return v;
  }
}

export function normalizeContent(type: string, raw: unknown): any {
  let c: any = parseMaybeJson(raw);
  if (typeof c === 'string') c = { text: c };
  c = c ?? {};
  if (type === 'RC:TxtMsg') return { ...c, text: String(c.text ?? c.content ?? '') };
  if (type === 'RC:StreamMsg') {
    return { ...c, text: String(c.text ?? c.content ?? ''), complete: c.isCompleted ?? c.complete ?? true };
  }
  if (type.startsWith('CC:')) {
    // Server REST sends `content: JSON.stringify(payload)`; some paths wrap it once more.
    const keys = Object.keys(c);
    if (keys.length === 1 && keys[0] === 'content') {
      const inner = parseMaybeJson(c.content);
      if (inner && typeof inner === 'object') return inner;
    }
  }
  return c;
}

interface WireMessage {
  id: string;
  channelType: ChannelKind;
  targetId: string;
  senderId: string;
  type: string;
  content: unknown;
  metadata?: Record<string, string>;
  sentAt: number;
}

function fromWire(w: WireMessage): ChatMessage {
  return {
    id: w.id,
    channel: { type: w.channelType, targetId: w.targetId },
    senderId: w.senderId,
    type: w.type,
    content: normalizeContent(w.type, w.content),
    metadata: w.metadata,
    sentAt: w.sentAt || Date.now(),
    mine: w.senderId === myId,
    status: 'sent',
  };
}

// ── Live stream ────────────────────────────────────────────────────────────
/** Ids already delivered, so a message that arrives both as the reply to my send and on the stream shows once. */
const seen = new Set<string>();
function firstTime(id: string) {
  if (seen.has(id)) return false;
  seen.add(id);
  if (seen.size > 2000) seen.delete(seen.values().next().value as string);
  return true;
}

function openStream(): Promise<void> {
  const token = getToken();
  if (!token) return Promise.reject(new Error('Not signed in'));
  eventSource?.close();
  setState('connecting');
  const es = new EventSource(`/api/chat/stream?token=${encodeURIComponent(token)}`);
  eventSource = es;
  es.addEventListener('message', (ev) => {
    try {
      const m = fromWire(JSON.parse((ev as MessageEvent<string>).data) as WireMessage);
      if (firstTime(m.id)) emit(m);
    } catch (err) {
      console.warn('[chat] bad stream event', err);
    }
  });
  es.addEventListener('typing', (ev) => {
    try {
      const d = JSON.parse((ev as MessageEvent<string>).data) as { channelType: ChannelKind; targetId: string; userId: string; typingType?: string };
      if (d.userId === myId) return;
      const tev = { channel: { type: d.channelType, targetId: d.targetId }, userId: d.userId, typingType: d.typingType || 'RC:TxtMsg', at: Date.now() };
      typingListeners.forEach((fn) => fn(tev));
    } catch {
      /* ignore */
    }
  });
  es.addEventListener('call', (ev) => {
    try {
      const sig = JSON.parse((ev as MessageEvent<string>).data) as CallSignal;
      signalListeners.forEach((fn) => fn(sig));
    } catch {
      /* ignore */
    }
  });
  // The browser reconnects an EventSource by itself; the state follows it.
  es.onerror = () => setState(es.readyState === EventSource.CLOSED ? 'disconnected' : 'connecting');
  return new Promise<void>((resolve) => {
    let done = false;
    const ok = () => {
      setState('connected');
      if (done) return;
      done = true;
      resolve();
      void import('../call/service').then((m) => m.onChatConnected()).catch(() => undefined);
    };
    es.onopen = ok;
    es.addEventListener('ready', ok);
    // Never hold a screen hostage to the stream: sends and history are plain requests and work without it.
    setTimeout(() => {
      if (!done) {
        done = true;
        resolve();
      }
    }, 4000);
  });
}

function listFrom<T>(r: unknown, key: string): T[] {
  if (Array.isArray(r)) return r as T[];
  if (r && typeof r === 'object' && Array.isArray((r as Record<string, unknown>)[key])) return (r as Record<string, T[]>)[key];
  return [];
}

// ── Facade ─────────────────────────────────────────────────────────────────
/** Kept for callers that retry on a provider's "sending too frequently" code; MIRA's own chat never returns it. */
export const SEND_TOO_FAST = 20604;

/** Thrown by a send that moderation stopped. */
export class BlockedError extends Error {}

async function sendRaw(channel: Channel, type: string, content: Record<string, unknown>): Promise<ChatMessage> {
  await engine.connect();
  const wireContent = type === 'RC:TxtMsg' ? { content: content.text } : content;
  let r: { id?: string; sentAt?: number; content?: unknown; blocked?: boolean };
  try {
    r = await api.post<typeof r>('/api/chat/send', { channelType: channel.type, targetId: channel.targetId, type, content: wireContent });
  } catch (err) {
    const e = err as { status?: number; body?: { blocked?: boolean } };
    if (e?.status === 422 && e?.body?.blocked) {
      const ev: BlockedEvent = { messageId: `blocked_${Date.now()}`, channel, blockType: 2 };
      blockedIds.set(ev.messageId, ev);
      blockedListeners.forEach((fn) => fn(ev));
      throw new BlockedError('Message blocked');
    }
    throw err;
  }
  const sent: ChatMessage = {
    id: String(r?.id ?? `m${Date.now()}`),
    channel,
    senderId: myId,
    type,
    content: normalizeContent(type, r?.content ?? wireContent),
    sentAt: Number(r?.sentAt ?? Date.now()),
    mine: true,
    status: 'sent',
  };
  if (firstTime(sent.id)) emit(sent);
  return sent;
}

export const engine = {
  /** Always MIRA's own chat. */
  get mode() {
    return state === 'idle' ? null : ('local' as const);
  },
  get state() {
    return state;
  },
  get userId() {
    return myId || useSession.getState().user?.id || '';
  },

  /** Connects once per session; safe to call from every screen. */
  connect(): Promise<void> {
    const s = useSession.getState();
    if (!s.user || !s.token) return Promise.reject(new Error('Not signed in'));
    const tokenKey = `${s.user.id}:${s.token}`;
    if (connectPromise && connectedToken === tokenKey) return connectPromise;
    connectedToken = tokenKey;
    myId = s.user.id;
    connectPromise = openStream().catch((err) => {
      connectPromise = null;
      connectedToken = null;
      setState('error');
      throw err;
    });
    return connectPromise;
  },

  async disconnect() {
    void import('../call/service').then((m) => m.endAllCalls()).catch(() => undefined);
    connectPromise = null;
    connectedToken = null;
    eventSource?.close();
    eventSource = null;
    seen.clear();
    setState('idle');
  },

  onMessage(cb: Listener<ChatMessage>) {
    messageListeners.add(cb);
    return () => {
      messageListeners.delete(cb);
    };
  },

  onTyping(cb: Listener<TypingEvent>) {
    typingListeners.add(cb);
    return () => {
      typingListeners.delete(cb);
    };
  },

  /** My message was blocked by moderation (shown as "Not delivered" with a notice). */
  onBlocked(cb: Listener<BlockedEvent>) {
    blockedListeners.add(cb);
    return () => {
      blockedListeners.delete(cb);
    };
  },

  isBlocked(messageId: string) {
    return blockedIds.has(messageId);
  },

  onStatus(cb: Listener<ConnState>) {
    statusListeners.add(cb);
    return () => {
      statusListeners.delete(cb);
    };
  },

  /** Call signalling from another user (see call/service.ts). */
  onSignal(cb: Listener<CallSignal>) {
    signalListeners.add(cb);
    return () => {
      signalListeners.delete(cb);
    };
  },

  /** Relays one call-signalling message to `to`. Resolves with whether that user has an app open right now. */
  async signal(to: string, data: Record<string, unknown>): Promise<{ online: boolean }> {
    const r = await api.post<{ online?: boolean }>('/api/chat/signal', { to, data });
    return { online: !!r?.online };
  },

  /** Newest page before `before` (ms), returned oldest → newest. */
  async history(channel: Channel, before?: number): Promise<ChatMessage[]> {
    await engine.connect();
    const qs = new URLSearchParams({ channelType: channel.type, targetId: channel.targetId, limit: String(HISTORY_PAGE), ...(before ? { before: String(before) } : {}) });
    const r = await api.get<unknown>(`/api/chat/history?${qs}`);
    return listFrom<WireMessage>(r, 'messages')
      .map((w) => ({ ...fromWire(w), channel }))
      .sort((a, b) => a.sentAt - b.sentAt);
  },

  sendText(channel: Channel, text: string) {
    return sendRaw(channel, 'RC:TxtMsg', { text });
  },

  sendCard(channel: Channel, type: string, content: object) {
    return sendRaw(channel, type, content as Record<string, unknown>);
  },

  sendVoice(channel: Channel, payload: VoicePayload) {
    return sendRaw(channel, CC_VOICE, payload as unknown as Record<string, unknown>);
  },

  /** Throttled typing indicator (direct and group channels). */
  sendTyping(channel: Channel, typingType = 'RC:TxtMsg') {
    if (state !== 'connected' || channel.type === 'system') return;
    const key = `${channelKey(channel)}|${typingType}`;
    const now = Date.now();
    if (now - (typingSentAt.get(key) ?? 0) < 4000) return;
    typingSentAt.set(key, now);
    api.post('/api/chat/typing', { channelType: channel.type, targetId: channel.targetId, typingType }).catch(() => undefined);
  },

  translate(items: TranslateRequest[], to: string): Promise<Map<string, string>> {
    return translateItems(items, to);
  },

  /** Clears the unread badge of a channel. */
  async markRead(channel: Channel, _messageIds: string[] = []) {
    if (!getToken()) return;
    api.post('/api/chat/read', { channelType: channel.type, targetId: channel.targetId }).catch(() => undefined);
  },

  /** The inbox: every channel with its latest message and unread count. */
  async listChannels(): Promise<ChannelSummary[]> {
    await engine.connect();
    const r = await api.get<unknown>('/api/chat/channels').catch(() => null);
    return listFrom<{ channelType: ChannelKind; targetId: string; latest: WireMessage | null; unread: number; updatedAt: number }>(r, 'channels').map((c) => {
      const channel = { type: c.channelType, targetId: c.targetId };
      return { channel, latest: c.latest ? { ...fromWire(c.latest), channel } : null, unread: c.unread || 0, updatedAt: c.updatedAt || 0 };
    });
  },
};

export type Engine = typeof engine;
