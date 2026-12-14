// Voice and video calls on plain browser WebRTC (RTCPeerConnection, peer to peer), signalled through MIRA's own
// chat server. No call SDK and no media server: audio / video flow directly between the two browsers.
//
// One call at a time, 1:1 only. The caller posts a CC:Call summary ("Voice call · 2:31", "Missed call") into the
// deal chat when the call ends. A global <CallLayer/> renders every phase from the store.
//
// ── Signalling protocol (v1) ────────────────────────────────────────────────
// Transport: engine.signal(toUserId, data) → POST /api/chat/signal → the server relays `data` over the SSE stream to
// EVERY open tab / device of that user → engine.onSignal({ from, data, at }). ICE servers: GET /api/chat/ice.
//
// Every signal is one JSON object:
//   { v: 1, t: <type>, id: <callId>, dev: <sender's device id>, to?: <target device id>, ...fields }
// `dev` is a random id per page load. A signal with `to` is for that one device; every other page drops it. The
// callee always sets `to` (the caller's device, learned from `ring`), so the caller's other tabs ignore the replies.
// The caller sets `to` once the call is bound to the device that accepted; before that (`ring`, `cancel`) it
// broadcasts to all of the callee's devices.
//
//   caller → callee
//     ring       { media: 'audio'|'video', x: CallExtra }   Re-sent every 2 s while ringing, so a phone woken by a
//                                                           push (it connects seconds later) still rings. Repeats of
//                                                           a known callId are ignored (they only feed the watchdog).
//     cancel     { reason, adev? }                          Broadcast. Stop ringing. reason: 'cancelled' | 'timeout'
//                                                           (callee shows "Missed"), or 'answered' | 'declined' |
//                                                           'busy' | 'glare' (quiet: another device dealt with it).
//                                                           With reason 'answered', the device whose id is `adev`
//                                                           is the one that took the call and ignores the signal.
//     offer      { sdp }                                    After `accept`; again later with iceRestart if ICE fails.
//   callee → caller
//     ringing    {}                                         This device is alerting ("Ringing…").
//     accept     {}                                         First one wins; the call is bound to its `dev`.
//     decline    {}                                         The call ends for every device (the caller broadcasts cancel).
//     busy       {}                                         A device of the callee is already on another call.
//     answer     { sdp }
//   both ways, once bound (always with `to`)
//     candidate  { c: RTCIceCandidateInit[] }               Trickle ICE, batched; queued until the remote description is set.
//     hangup     {}                                         The call is over.
//     state      { mic: boolean, cam: boolean }             My microphone / camera is on or off.
//     switch     { media, tx }                              Ask to change voice ↔ video. To voice needs no question.
//     switch-reply { tx, ok, media }                        The answer.
//
// Media: the caller's offer always carries one audio and one video m-line, both sendrecv, plus a pre-agreed data
// channel ({ negotiated: true, id: 0 }, label 'ctl') that carries nothing: its close event tells each side at once
// that the other closed its peer connection (a client that does not open it simply never gets that hint). A voice
// call simply sends no video track. Voice ↔ video therefore needs no SDP renegotiation: after `switch-reply { ok }` each side puts its
// camera track on (or takes it off) the video sender with replaceTrack. Only the caller ever creates offers.
//
// Edge cases:
//   several devices   all ring; the first `accept` binds the call and the caller broadcasts cancel/answered (adev).
//   late joiner       the `ring` repeats; a callee that hears no ring for 10 s stops ringing ("Missed").
//   no answer         the caller gives up after 60 s (cancel/timeout); the callee's own guard is 75 s.
//   busy              a device already in another call answers `busy`; the caller shows "busy".
//   glare             both ring each other at once: the lower user id stays the caller and ignores the other ring;
//                     the higher one drops its own call quietly (cancel/glare) and shows the incoming call.
//   lost end signal   the peer connection is failed / disconnected for 8 s, or closed → the call ends locally.
//                     A call that does not connect within 25 s of `accept` ends as failed.
import { create } from 'zustand';
import { CC_CALL, type CallOutcome, type CallPayload } from '@shared/cards';
import { engine, type CallSignal, type Channel } from '../chat/engine';
import { api } from '../lib/api';
import { ringPhone, stopRingingPhone } from './ringPush';
import { useSession } from '../store/session';
import type { TrustLike } from '../components/TrustBadge';

export type CallMedia = 'audio' | 'video';
export type CallPhase = 'idle' | 'outgoing' | 'incoming' | 'connecting' | 'active' | 'ended' | 'notice';
/** Why a call could not start: shown as a friendly sheet instead of a broken call screen. */
export type CallNotice = 'off' | 'permission' | 'insecure' | 'failed' | 'in_call';
/** What the "ended" screen says. */
export type CallResult = 'ended' | 'no_answer' | 'declined' | 'busy' | 'cancelled' | 'missed' | 'failed';
export type CallAvailability = 'unknown' | 'on' | 'off' | 'unsupported';

export interface CallPeer {
  userId: string;
  name: string;
  accent?: string | null;
  trust?: TrustLike;
  /** One short line under the name: "Stitching unit · Tiruppur" or "Trade Desk". */
  sub?: string | null;
}

/** Where the call belongs: the deal chat that receives the summary, and the conversation to open. */
export interface CallContext {
  channel?: Channel | null;
  conversationId?: string | null;
}

/** Caller identity and context, sent to the callee in `ring.x` (the callee has no other way to know the name). */
interface CallExtra {
  v: 1;
  name: string;
  accent?: string | null;
  trust?: number | null;
  sub?: string | null;
  ch?: string | null;
  conv?: string | null;
}

interface CallState {
  phase: CallPhase;
  availability: CallAvailability;
  media: CallMedia;
  direction: 'out' | 'in' | null;
  peer: CallPeer | null;
  context: CallContext | null;
  callId: string | null;
  /** Remote device is ringing (outgoing). */
  ringing: boolean;
  startedAt: number | null;
  micOn: boolean;
  camOn: boolean;
  remoteMicOff: boolean;
  remoteCamOff: boolean;
  /** Pending upgrade request from the other side. */
  videoRequest: { transactionId: string } | null;
  /** My own pending media-type change. */
  switching: boolean;
  /** Short status line (e.g. "Staying on voice"). Cleared after a few seconds. */
  flash: string | null;
  result: CallResult | null;
  durationSec: number;
  notice: CallNotice | null;
  /** Status of the signalling request that failed (HTTP status; logged too). */
  errorCode: number | null;
  outputs: number;
  cameras: number;
}

const IDLE: Omit<CallState, 'availability' | 'outputs' | 'cameras'> = {
  phase: 'idle',
  media: 'audio',
  direction: null,
  peer: null,
  context: null,
  callId: null,
  ringing: false,
  startedAt: null,
  micOn: true,
  camOn: true,
  remoteMicOff: false,
  remoteCamOff: false,
  videoRequest: null,
  switching: false,
  flash: null,
  result: null,
  durationSec: 0,
  notice: null,
  errorCode: null,
};

function supported(): boolean {
  return typeof window !== 'undefined' && typeof RTCPeerConnection !== 'undefined' && !!navigator.mediaDevices?.getUserMedia;
}

export const useCallStore = create<CallState>(() => ({ ...IDLE, availability: supported() ? 'unknown' : 'unsupported', outputs: 0, cameras: 0 }));
const set = (p: Partial<CallState>) => useCallStore.setState(p);
const get = () => useCallStore.getState();

// ── Timings ─────────────────────────────────────────────────────────────────
const RING_RESEND_MS = 2_000;
/** The caller gives up ("No answer"). */
const RING_TIMEOUT_MS = 60_000;
/** The callee's own limit, if the caller's cancel / timeout signal is lost. */
const RING_LIMIT_MS = 75_000;
/** The callee stops ringing when the repeating `ring` goes silent for this long. */
const RING_SILENCE_MS = 10_000;
/** From `accept` to a connected peer connection. */
const CONNECT_TIMEOUT_MS = 25_000;
/** How long the peer connection may stay failed / disconnected before the call ends. */
const DROP_GRACE_MS = 8_000;
const SWITCH_TIMEOUT_MS = 30_000;

// ── Bootstrap ───────────────────────────────────────────────────────────────
const rid = () => (typeof crypto !== 'undefined' && crypto.randomUUID ? crypto.randomUUID() : `${Date.now().toString(36)}${Math.random().toString(36).slice(2)}`);
/** This page's device id: lets a call bind to one of a user's several tabs / devices. */
const DEVICE = rid().replace(/-/g, '').slice(0, 16);

const DEFAULT_ICE: RTCIceServer[] = [{ urls: ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'] }];
let icePromise: Promise<RTCIceServer[]> | null = null;
/** STUN / TURN servers from the server (GET /api/chat/ice), fetched once; the public STUN default if that fails. */
function iceServers(): Promise<RTCIceServer[]> {
  icePromise ??= api
    .get<{ iceServers?: RTCIceServer[] }>('/api/chat/ice')
    .then((r) => (Array.isArray(r?.iceServers) && r.iceServers.length ? r.iceServers : DEFAULT_ICE))
    .catch((err) => {
      console.info('[call] ICE servers not loaded, using public STUN:', (err as Error)?.message);
      icePromise = null; // try again on the next call
      return DEFAULT_ICE;
    });
  // Never hold a call up for this request.
  return Promise.race([icePromise, new Promise<RTCIceServer[]>((r) => setTimeout(() => r(DEFAULT_ICE), 3000))]);
}

let offSignal: (() => void) | null = null;
/** Starts listening for call signals. Safe to call repeatedly; never throws. */
export function initCallEngine(): Promise<void> {
  if (!supported()) {
    set({ availability: 'unsupported' });
    return Promise.resolve();
  }
  offSignal ??= engine.onSignal(onSignal);
  return Promise.resolve();
}

/** Chat is connected: calls can be placed and received from now on. */
export function onChatConnected() {
  void initCallEngine();
  if (!supported()) return;
  if (get().availability !== 'on') set({ availability: 'on' });
  void iceServers();
}

// ── Media elements (created once, moved into the call screen by <VideoSlot>) ─
let localVideo: HTMLVideoElement | null = null;
let remoteVideo: HTMLVideoElement | null = null;
/** Remote sound plays here, so a voice call needs no <video> on screen. */
let remoteAudio: HTMLAudioElement | null = null;
function makeVideo() {
  const v = document.createElement('video');
  v.autoplay = true;
  v.playsInline = true;
  v.muted = true; // sound comes from remoteAudio; a muted video is always allowed to autoplay
  v.setAttribute('playsinline', '');
  return v;
}
export function videoElements() {
  localVideo ??= makeVideo();
  remoteVideo ??= makeVideo();
  return { local: localVideo, remote: remoteVideo };
}

function showLocal() {
  const { local } = videoElements();
  const tracks = rt?.local?.getVideoTracks() ?? [];
  local.srcObject = tracks.length ? new MediaStream(tracks) : null;
  if (tracks.length) void local.play().catch(() => undefined);
}

function showRemote(track: MediaStreamTrack) {
  if (track.kind === 'video') {
    const { remote } = videoElements();
    remote.srcObject = new MediaStream([track]);
    void remote.play().catch(() => undefined);
  } else {
    remoteAudio ??= new Audio();
    remoteAudio.autoplay = true;
    remoteAudio.srcObject = new MediaStream([track]);
    void remoteAudio.play().catch((err) => console.warn('[call] remote audio did not start', err));
  }
}

// ── The call in progress (everything that is not UI state) ──────────────────
interface Runtime {
  id: string;
  peerId: string;
  role: 'caller' | 'callee';
  /** The other side's device this call is bound to (callee: the caller's; caller: the one that accepted). */
  remoteDev: string | null;
  /** The first `ring` went out (caller). */
  rang: boolean;
  pc: RTCPeerConnection | null;
  local: MediaStream | null;
  /** Remote candidates that arrived before the remote description. */
  queued: RTCIceCandidateInit[];
  /** My candidates waiting to go out in one batch. */
  outbox: RTCIceCandidateInit[];
  outboxTimer: ReturnType<typeof setTimeout> | null;
  /** Signals go out one at a time, in order. */
  chain: Promise<unknown>;
  timers: Set<ReturnType<typeof setTimeout>>;
  ringResend: ReturnType<typeof setInterval> | null;
  lastRingAt: number;
  dropTimer: ReturnType<typeof setTimeout> | null;
  /** Camera opened for my own pending switch to video. */
  pendingCam: MediaStreamTrack | null;
  switchTx: string | null;
}
let rt: Runtime | null = null;

function newRuntime(id: string, peerId: string, role: Runtime['role'], remoteDev: string | null): Runtime {
  return {
    id, peerId, role, remoteDev, rang: false, pc: null, local: null, queued: [], outbox: [], outboxTimer: null,
    chain: Promise.resolve(), timers: new Set(), ringResend: null, lastRingAt: Date.now(), dropTimer: null, pendingCam: null, switchTx: null,
  };
}

/** A timer that dies with the call. */
function later(r: Runtime, ms: number, fn: () => void) {
  const t = setTimeout(() => {
    r.timers.delete(t);
    if (rt === r) fn();
  }, ms);
  r.timers.add(t);
  return t;
}

/** Closes the peer connection, stops the microphone / camera and every timer of the call. */
function release(r: Runtime | null = rt) {
  if (!r) return;
  if (rt === r) rt = null;
  r.timers.forEach((t) => clearTimeout(t));
  r.timers.clear();
  if (r.ringResend) clearInterval(r.ringResend);
  if (r.outboxTimer) clearTimeout(r.outboxTimer);
  if (r.dropTimer) clearTimeout(r.dropTimer);
  r.ringResend = r.outboxTimer = r.dropTimer = null;
  r.pendingCam?.stop();
  r.pendingCam = null;
  if (r.pc) {
    r.pc.onicecandidate = r.pc.ontrack = r.pc.onconnectionstatechange = r.pc.oniceconnectionstatechange = null;
    try {
      r.pc.close();
    } catch {
      /* already closed */
    }
    r.pc = null;
  }
  r.local?.getTracks().forEach((t) => t.stop());
  r.local = null;
  for (const el of [localVideo, remoteVideo, remoteAudio]) if (el) el.srcObject = null;
}

/** Sends one signal of call `r` (in order). `to` = one device, null = all of the user's devices. */
function send(r: Runtime, t: string, fields: Record<string, unknown> = {}, to: string | null = r.remoteDev): Promise<{ online: boolean } | null> {
  const data = { v: 1, t, id: r.id, dev: DEVICE, ...(to ? { to } : {}), ...fields };
  const p = r.chain.then(() => engine.signal(r.peerId, data));
  r.chain = p.catch(() => undefined);
  return p.catch((err) => {
    console.warn(`[call] signal ${t} not sent`, (err as Error)?.message ?? err);
    return null;
  });
}

/** A reply to a call this page is not (or no longer) part of. */
function reply(toUser: string, id: string, t: string, to: string | null, fields: Record<string, unknown> = {}) {
  void engine.signal(toUser, { v: 1, t, id, dev: DEVICE, ...(to ? { to } : {}), ...fields }).catch(() => undefined);
}

// ── Ring tones (Web Audio, no files) ─────────────────────────────────────────
let audioCtx: AudioContext | null = null;
let ringTimer: ReturnType<typeof setInterval> | null = null;
function tone(freqs: number[], ms: number, gain = 0.05) {
  try {
    audioCtx ??= new AudioContext();
    if (audioCtx.state === 'suspended') void audioCtx.resume();
    const now = audioCtx.currentTime;
    const g = audioCtx.createGain();
    g.gain.setValueAtTime(0, now);
    g.gain.linearRampToValueAtTime(gain, now + 0.03);
    g.gain.setValueAtTime(gain, now + ms / 1000 - 0.05);
    g.gain.linearRampToValueAtTime(0, now + ms / 1000);
    g.connect(audioCtx.destination);
    for (const f of freqs) {
      const o = audioCtx.createOscillator();
      o.frequency.value = f;
      o.connect(g);
      o.start(now);
      o.stop(now + ms / 1000);
    }
  } catch {
    /* audio blocked until the user interacts: silent ring */
  }
}
function startRing(kind: 'in' | 'out') {
  stopRing();
  const play = () => {
    if (kind === 'out') tone([440, 480], 1200, 0.035);
    else {
      tone([660, 880], 350, 0.06);
      setTimeout(() => tone([660, 880], 350, 0.06), 450);
      navigator.vibrate?.([300, 150, 300]);
    }
  };
  play();
  ringTimer = setInterval(play, kind === 'out' ? 3500 : 2600);
}
function stopRing() {
  if (ringTimer) clearInterval(ringTimer);
  ringTimer = null;
}

// ── Helpers ─────────────────────────────────────────────────────────────────
let flashTimer: ReturnType<typeof setTimeout> | null = null;
function flash(text: string) {
  set({ flash: text });
  if (flashTimer) clearTimeout(flashTimer);
  flashTimer = setTimeout(() => set({ flash: null }), 3500);
}

let endTimer: ReturnType<typeof setTimeout> | null = null;
function toIdle(delay = 0) {
  if (endTimer) clearTimeout(endTimer);
  const go = () => {
    endTimer = null;
    const { availability, outputs, cameras } = get();
    useCallStore.setState({ ...IDLE, availability, outputs, cameras }, true);
  };
  if (delay) endTimer = setTimeout(go, delay);
  else go();
}

const busyPhase = (p: CallPhase) => p !== 'idle' && p !== 'ended' && p !== 'notice';

/**
 * Opens the microphone (and the camera for a video call). A refusal comes back as a notice, so the user sees a
 * clear message. No camera on this device: a video call still works as voice on our side.
 */
async function capture(media: CallMedia): Promise<{ stream: MediaStream } | { notice: CallNotice }> {
  if (!window.isSecureContext) return { notice: 'insecure' };
  if (!supported()) return { notice: 'failed' };
  try {
    return { stream: await navigator.mediaDevices.getUserMedia({ audio: true, video: media === 'video' ? { facingMode: 'user' } : false }) };
  } catch (err) {
    const name = (err as DOMException)?.name;
    console.warn('[call] getUserMedia failed', name, err);
    if (name === 'NotAllowedError' || name === 'SecurityError') return { notice: 'permission' };
    if (media === 'video' && (name === 'NotFoundError' || name === 'OverconstrainedError')) {
      try {
        return { stream: await navigator.mediaDevices.getUserMedia({ audio: true }) };
      } catch (err2) {
        console.warn('[call] getUserMedia (audio only) failed', (err2 as DOMException)?.name, err2);
      }
    }
    return { notice: 'permission' };
  }
}

/** Opens only the camera (switching a voice call to video). null track = this device has no camera. */
async function captureCamera(deviceId?: string): Promise<{ track: MediaStreamTrack | null } | { notice: CallNotice }> {
  if (!window.isSecureContext) return { notice: 'insecure' };
  try {
    const s = await navigator.mediaDevices.getUserMedia({ video: deviceId ? { deviceId: { exact: deviceId } } : { facingMode: 'user' } });
    return { track: s.getVideoTracks()[0] ?? null };
  } catch (err) {
    const name = (err as DOMException)?.name;
    console.warn('[call] camera not opened', name, err);
    if (name === 'NotFoundError' || name === 'OverconstrainedError') return { track: null };
    return { notice: 'permission' };
  }
}

async function devicesOf(kind: MediaDeviceKind): Promise<MediaDeviceInfo[]> {
  try {
    return (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === kind && d.deviceId);
  } catch {
    return [];
  }
}

async function countDevices() {
  const [outs, cams] = await Promise.all([devicesOf('audiooutput'), devicesOf('videoinput')]);
  set({ outputs: outs.length, cameras: cams.length });
}

function myIdentity(): Omit<CallExtra, 'v' | 'ch' | 'conv'> & { name: string } {
  const s = sessionSnapshot();
  if (s.role === 'agent' || s.role === 'supervisor') return { name: s.userName || 'Trade Desk', sub: 'Trade Desk' };
  return { name: s.businessName || s.userName || '', accent: s.accent, trust: s.trust, sub: s.city };
}

function sessionSnapshot() {
  const s = useSession.getState();
  const trust = s.trust?.score ?? (s.business?.trust as { score?: number } | undefined)?.score ?? null;
  return {
    role: s.user?.role,
    userName: s.user?.name ?? '',
    businessName: s.business?.name ?? '',
    accent: s.business?.accent ?? null,
    city: s.business?.city ?? null,
    trust: typeof trust === 'number' ? trust : null,
  };
}

function showNotice(notice: CallNotice, code?: number) {
  stopRing();
  release();
  set({ phase: 'notice', notice, errorCode: code ?? null });
}

/** Tells the other side whether my microphone and camera are on. */
function sendState(r: Runtime) {
  if (!r.remoteDev) return;
  const st = get();
  void send(r, 'state', { mic: st.micOn, cam: st.media === 'video' && st.camOn });
}

// ── Peer connection ─────────────────────────────────────────────────────────
function sender(r: Runtime, kind: 'audio' | 'video'): RTCRtpSender | null {
  return r.pc?.getTransceivers().find((t) => t.receiver.track?.kind === kind)?.sender ?? null;
}

async function createPeer(r: Runtime): Promise<RTCPeerConnection> {
  const servers = await iceServers();
  const pc = new RTCPeerConnection({ iceServers: servers });
  r.pc = pc;
  // Both sides open the same pre-agreed data channel. Nothing is sent on it: it closes the moment the other side
  // closes its peer connection, which is the fastest sign that they left when their `hangup` signal is lost.
  try {
    const ctl = pc.createDataChannel('ctl', { negotiated: true, id: 0 });
    ctl.onclose = () => {
      if (rt !== r || r.pc !== pc) return;
      setTimeout(() => {
        if (rt !== r || r.pc !== pc || get().callId !== r.id) return;
        testDrop('all', true);
        console.warn(`[call] the other side closed the connection without a hangup signal · callId ${r.id}; ending here`);
        if (get().startedAt) finish('ended', 'completed');
        else lostConnection(r);
      }, 1500);
    };
  } catch (err) {
    console.info('[call] no control channel', (err as Error)?.message);
  }
  pc.onicecandidate = (ev) => {
    if (!ev.candidate || rt !== r) return;
    r.outbox.push(ev.candidate.toJSON());
    r.outboxTimer ??= setTimeout(() => {
      r.outboxTimer = null;
      const c = r.outbox.splice(0);
      if (c.length && rt === r) void send(r, 'candidate', { c });
    }, 120);
  };
  pc.ontrack = (ev) => {
    if (rt === r) showRemote(ev.track);
  };
  const onState = () => {
    if (rt !== r || r.pc !== pc) return;
    const ice = pc.iceConnectionState;
    // Older browsers have no connectionState: fall back to the ICE state.
    const cs: string = (pc.connectionState as RTCPeerConnectionState | undefined) ?? (ice === 'completed' ? 'connected' : ice);
    const up = cs === 'connected';
    console.info(`[call] peer connection ${cs} · ice ${ice}`);
    if (up) {
      if (r.dropTimer) clearTimeout(r.dropTimer);
      r.dropTimer = null;
      connected(r);
      return;
    }
    if (cs === 'closed') return lostConnection(r);
    if (cs === 'failed' || cs === 'disconnected') {
      // Only the caller makes offers: it tries one ICE restart; either way the call ends if this lasts.
      if (cs === 'failed' && r.role === 'caller') void makeOffer(r, true);
      r.dropTimer ??= setTimeout(() => {
        r.dropTimer = null;
        if (rt === r) lostConnection(r);
      }, DROP_GRACE_MS);
    }
  };
  pc.onconnectionstatechange = onState;
  pc.oniceconnectionstatechange = onState;
  return pc;
}

async function makeOffer(r: Runtime, iceRestart = false) {
  const pc = r.pc;
  if (!pc || pc.signalingState !== 'stable') return;
  try {
    const offer = await pc.createOffer(iceRestart ? { iceRestart: true } : undefined);
    await pc.setLocalDescription(offer);
    if (rt === r) void send(r, 'offer', { sdp: pc.localDescription?.sdp ?? offer.sdp });
  } catch (err) {
    console.warn('[call] offer failed', err);
    if (rt === r && !iceRestart) lostConnection(r);
  }
}

/** Caller, after `accept`: one audio and one video m-line (the video one carries no track on a voice call). */
async function startPeerAsCaller(r: Runtime) {
  try {
    const pc = await createPeer(r);
    if (rt !== r) return;
    const stream = r.local;
    pc.addTransceiver(stream?.getAudioTracks()[0] ?? 'audio', { direction: 'sendrecv', streams: stream ? [stream] : [] });
    pc.addTransceiver(stream?.getVideoTracks()[0] ?? 'video', { direction: 'sendrecv', streams: stream ? [stream] : [] });
    await makeOffer(r);
  } catch (err) {
    console.warn('[call] peer connection could not start', err);
    if (rt === r) lostConnection(r);
  }
}

async function onOffer(r: Runtime, sdp: string) {
  try {
    const pc = r.pc ?? (await createPeer(r));
    if (rt !== r) return;
    await pc.setRemoteDescription({ type: 'offer', sdp });
    // Send on the caller's two m-lines: my microphone, and my camera when this is a video call.
    for (const t of pc.getTransceivers()) {
      const kind = t.receiver.track?.kind;
      if (kind !== 'audio' && kind !== 'video') continue;
      t.direction = 'sendrecv';
      const track = (kind === 'audio' ? r.local?.getAudioTracks()[0] : r.local?.getVideoTracks()[0]) ?? null;
      if (t.sender.track !== track) await t.sender.replaceTrack(track);
    }
    await flushCandidates(r);
    const answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    if (rt === r) void send(r, 'answer', { sdp: pc.localDescription?.sdp ?? answer.sdp });
  } catch (err) {
    console.warn('[call] could not answer the offer', err);
    if (rt === r) lostConnection(r);
  }
}

async function onAnswer(r: Runtime, sdp: string) {
  const pc = r.pc;
  if (!pc || pc.signalingState !== 'have-local-offer') return;
  try {
    await pc.setRemoteDescription({ type: 'answer', sdp });
    await flushCandidates(r);
  } catch (err) {
    console.warn('[call] could not apply the answer', err);
    if (rt === r) lostConnection(r);
  }
}

async function flushCandidates(r: Runtime) {
  const pc = r.pc;
  if (!pc?.remoteDescription) return;
  for (const c of r.queued.splice(0)) await pc.addIceCandidate(c).catch((err) => console.info('[call] candidate ignored', (err as Error)?.message));
}

function connected(r: Runtime) {
  const st = get();
  if (st.callId !== r.id || st.phase === 'ended' || st.phase === 'idle') return;
  if (st.phase === 'active') return; // back after a short drop
  stopRing();
  set({ phase: 'active', startedAt: st.startedAt ?? Date.now() });
  sendState(r);
  void countDevices();
  console.info(`[call] connected · callId ${r.id}`);
}

/** The peer connection is gone (or never came up): end the call here, and tell the other side if it can hear. */
function lostConnection(r: Runtime) {
  const st = get();
  if (rt !== r || st.callId !== r.id) return;
  testDrop('all', true);
  console.warn(`[call] connection lost · callId ${r.id}; ending here`);
  void send(r, 'hangup');
  if (st.startedAt) finish('failed', 'completed');
  else finish('failed', 'missed');
}

// ── Public actions ──────────────────────────────────────────────────────────
/** Starts a 1:1 voice or video call to `peer`. The summary goes to `context.channel` when it ends. */
export async function startCall(peer: CallPeer, media: CallMedia, context: CallContext = {}) {
  const st = get();
  if (busyPhase(st.phase)) {
    set({ phase: st.phase }); // ignore double taps
    return;
  }
  release();
  toIdle();
  set({ peer, media, context, direction: 'out' });

  if (!window.isSecureContext) return showNotice('insecure');
  if (!supported()) {
    set({ availability: 'unsupported' });
    return showNotice('failed');
  }
  void initCallEngine();

  const callId = rid();
  const r = (rt = newRuntime(callId, peer.userId, 'caller', null));
  set({ phase: 'outgoing', callId, ringing: false, micOn: true, camOn: media === 'video' });
  const cap = await capture(media);
  if (rt !== r || get().phase !== 'outgoing') {
    // Cancelled (or replaced by an incoming call) while the permission prompt was open.
    if ('stream' in cap) cap.stream.getTracks().forEach((t) => t.stop());
    return;
  }
  if ('notice' in cap) return showNotice(cap.notice);
  r.local = cap.stream;
  set({ camOn: media === 'video' && cap.stream.getVideoTracks().length > 0 });
  showLocal();

  const extra: CallExtra = { v: 1, ...myIdentity(), ch: context.channel?.targetId ?? null, conv: context.conversationId ?? null };
  const ring = () => engine.signal(peer.userId, { v: 1, t: 'ring', id: callId, dev: DEVICE, media, x: extra });
  startRing('out');
  let first: { online: boolean };
  try {
    first = await ring();
  } catch (err) {
    const status = (err as { status?: number })?.status;
    console.warn('[call] the call could not be placed', status, (err as Error)?.message ?? err);
    if (rt !== r) return;
    return showNotice('failed', typeof status === 'number' && status > 0 ? status : undefined);
  }
  if (rt !== r || get().phase !== 'outgoing') {
    // The hang-up was pressed while the first ring was in flight.
    if (rt !== r) reply(peer.userId, callId, 'cancel', null, { reason: 'cancelled' });
    return;
  }
  r.rang = true;
  console.info(`[call] calling ${peer.userId} (${media}) · callId ${callId} · ${first.online ? 'online' : 'no app open'}`);
  // The callee may only connect in a few seconds (a phone woken by the push below): keep ringing.
  r.ringResend = setInterval(() => {
    if (rt !== r || r.remoteDev || get().phase !== 'outgoing') return;
    void ring().catch(() => undefined);
  }, RING_RESEND_MS);
  later(r, RING_TIMEOUT_MS, () => {
    if (r.remoteDev || get().phase !== 'outgoing') return;
    console.info(`[call] no answer after ${RING_TIMEOUT_MS / 1000}s · callId ${callId}`);
    void send(r, 'cancel', { reason: 'timeout' }, null);
    finish('no_answer', 'missed');
  });
  // Wake the callee's phone if their app is closed (push); the call itself rings through the signals above.
  if (context.conversationId) ringPhone({ callId, conversationId: context.conversationId, toUserId: peer.userId, media });
}

/** Accept was asked for before the ring reached this page (the phone's own call screen, app just woken). */
let acceptAsked = 0;

export async function acceptCall() {
  const st = get();
  const r = rt;
  if (st.phase !== 'incoming' || !r || r.id !== st.callId) {
    if (st.phase === 'idle') acceptAsked = Date.now();
    return;
  }
  acceptAsked = 0;
  stopRing();
  set({ phase: 'connecting' });
  const cap = await capture(st.media);
  if (rt !== r || get().phase !== 'connecting') {
    if ('stream' in cap) cap.stream.getTracks().forEach((t) => t.stop());
    return;
  }
  if ('notice' in cap) {
    void send(r, 'decline');
    done(r.id);
    return showNotice(cap.notice);
  }
  r.local = cap.stream;
  set({ camOn: st.media === 'video' && cap.stream.getVideoTracks().length > 0 });
  showLocal();
  later(r, CONNECT_TIMEOUT_MS, () => {
    if (get().phase === 'connecting') lostConnection(r);
  });
  const sent = await send(r, 'accept');
  if (!sent && rt === r) lostConnection(r);
}

/** Decline (incoming), cancel (outgoing) or hang up (active). */
export async function hangUp() {
  const st = get();
  const r = rt;
  stopRing();
  if (st.phase === 'notice' || st.phase === 'ended') return toIdle();
  if (st.phase === 'idle') return;
  if (!r) {
    // No call behind the screen (should not happen): never leave it stuck.
    return finish(st.direction === 'out' ? 'cancelled' : 'ended', null);
  }
  if (st.direction === 'in') {
    if (!st.startedAt) {
      // Declined, or closed while connecting: no "ended" screen on my side.
      void send(r, st.phase === 'incoming' ? 'decline' : 'hangup');
      done(r.id);
      release(r);
      toIdle();
      return;
    }
    void send(r, 'hangup');
    return finish('ended', 'completed');
  }
  if (st.startedAt) {
    void send(r, 'hangup');
    return finish('ended', 'completed');
  }
  if (!r.rang) {
    // Still asking for permission / sending the first ring: nobody has heard of this call yet.
    return finish('cancelled', null);
  }
  if (r.remoteDev) void send(r, 'hangup');
  else void send(r, 'cancel', { reason: 'cancelled' }, null);
  finish('cancelled', 'cancelled');
}

export async function toggleMic() {
  const st = get();
  const r = rt;
  if (!r?.local) return;
  const on = !st.micOn;
  r.local.getAudioTracks().forEach((t) => (t.enabled = on));
  set({ micOn: on });
  sendState(r);
}

export async function toggleCamera() {
  const st = get();
  const r = rt;
  if (!r?.local || st.media !== 'video') return;
  const on = !st.camOn;
  if (on && !r.local.getVideoTracks().length) {
    // The camera was not open (none found when the call started): try again now.
    const cam = await captureCamera();
    if (rt !== r || !('track' in cam) || !cam.track) return;
    r.local.addTrack(cam.track);
    await sender(r, 'video')?.replaceTrack(cam.track).catch(() => undefined);
    showLocal();
  }
  r.local.getVideoTracks().forEach((t) => (t.enabled = on));
  set({ camOn: on });
  sendState(r);
}

let camIdx = 0;
export async function flipCamera() {
  const r = rt;
  if (!r?.local || get().media !== 'video') return;
  const cams = await devicesOf('videoinput');
  if (cams.length < 2) return;
  camIdx = (camIdx + 1) % cams.length;
  const old = r.local.getVideoTracks();
  // Phones often cannot open two cameras at once: let go of the current one first.
  old.forEach((t) => t.stop());
  const cam = await captureCamera(cams[camIdx].deviceId);
  if (rt !== r) {
    if ('track' in cam) cam.track?.stop();
    return;
  }
  old.forEach((t) => r.local?.removeTrack(t));
  const track = 'track' in cam ? cam.track : null;
  if (track) {
    track.enabled = get().camOn;
    r.local.addTrack(track);
  } else {
    console.warn('[call] the other camera did not open');
    set({ camOn: false });
    sendState(r);
  }
  await sender(r, 'video')?.replaceTrack(track).catch(() => undefined);
  showLocal();
}

let outIdx = 0;
/** Cycles the audio output (speaker / headset) where the browser exposes more than one. */
export async function cycleSpeaker(): Promise<string | null> {
  const outs = await devicesOf('audiooutput');
  const el = remoteAudio as (HTMLAudioElement & { setSinkId?: (id: string) => Promise<void> }) | null;
  if (outs.length < 2 || !el?.setSinkId) return null;
  outIdx = (outIdx + 1) % outs.length;
  try {
    await el.setSinkId(outs[outIdx].deviceId);
  } catch (err) {
    console.warn('[call] audio output not changed', err);
    return null;
  }
  return outs[outIdx].label || null;
}

/** Puts the agreed media type into effect on my side (no renegotiation: the video m-line is always there). */
async function applyMedia(r: Runtime, media: CallMedia, cam: MediaStreamTrack | null = null) {
  if (rt !== r || !r.local) {
    cam?.stop();
    return;
  }
  const old = r.local.getVideoTracks();
  if (media === 'video') {
    const track = cam ?? old[0] ?? null;
    if (cam) {
      old.forEach((t) => {
        t.stop();
        r.local?.removeTrack(t);
      });
      r.local.addTrack(cam);
    }
    if (track) track.enabled = true;
    await sender(r, 'video')?.replaceTrack(track).catch((err) => console.warn('[call] camera not sent', err));
    set({ media: 'video', camOn: !!track, switching: false, videoRequest: null });
  } else {
    cam?.stop();
    old.forEach((t) => {
      t.stop();
      r.local?.removeTrack(t);
    });
    await sender(r, 'video')?.replaceTrack(null).catch(() => undefined);
    set({ media: 'audio', camOn: false, switching: false, videoRequest: null });
  }
  showLocal();
  sendState(r);
  void countDevices();
}

function endSwitch(r: Runtime, keepCam = false) {
  if (!keepCam) r.pendingCam?.stop();
  r.pendingCam = null;
  r.switchTx = null;
  if (rt === r) set({ switching: false });
}

/** Asks the other side to switch between voice and video (1:1 only). */
export async function switchMedia() {
  const st = get();
  const r = rt;
  if (!r || st.phase !== 'active' || st.switching) return;
  const target: CallMedia = st.media === 'audio' ? 'video' : 'audio';
  set({ switching: true });
  let cam: MediaStreamTrack | null = null;
  if (target === 'video') {
    const c = await captureCamera();
    if (rt !== r || get().phase !== 'active') {
      if ('track' in c) c.track?.stop();
      return;
    }
    if ('notice' in c) {
      set({ switching: false });
      return flash(c.notice);
    }
    cam = c.track;
  }
  const tx = rid();
  r.pendingCam = cam;
  r.switchTx = tx;
  later(r, SWITCH_TIMEOUT_MS, () => {
    if (r.switchTx === tx) endSwitch(r);
  });
  const sent = await send(r, 'switch', { media: target, tx });
  if (!sent && r.switchTx === tx) endSwitch(r);
}

export async function answerVideoRequest(agree: boolean) {
  const st = get();
  const r = rt;
  if (!r || !st.videoRequest) return;
  const { transactionId } = st.videoRequest;
  set({ videoRequest: null });
  let cam: MediaStreamTrack | null = null;
  if (agree) {
    const c = await captureCamera();
    if ('notice' in c) agree = false;
    else cam = c.track;
  }
  if (rt !== r || get().phase !== 'active') {
    cam?.stop();
    return;
  }
  void send(r, 'switch-reply', { tx: transactionId, ok: agree, media: 'video' });
  if (agree) await applyMedia(r, 'video', cam);
}

/** Logout / unload: end anything in progress and drop the media. */
export function endAllCalls() {
  stopRing();
  const st = get();
  const r = rt;
  if (r && busyPhase(st.phase)) {
    if (st.direction === 'in') void send(r, st.phase === 'incoming' ? 'decline' : 'hangup');
    else if (r.remoteDev) void send(r, 'hangup');
    else if (r.rang) void send(r, 'cancel', { reason: 'cancelled' }, null);
    if (st.direction === 'out') stopRingingPhone(st.callId, 'ended');
    done(r.id);
  }
  release();
  toIdle();
}

if (typeof window !== 'undefined') window.addEventListener('pagehide', () => endAllCalls());

// ── Ending and the chat summary ─────────────────────────────────────────────
/** Last call that reached finish(): every end path funnels here, and only the first one counts. */
let finishedCallId: string | null = null;
/** Calls this page is done with (finished, declined, answered elsewhere): a late `ring` repeat must not ring again. */
const doneCalls: string[] = [];
function done(id: string | null) {
  if (!id || doneCalls.includes(id)) return;
  doneCalls.push(id);
  if (doneCalls.length > 50) doneCalls.shift();
}

function finish(result: CallResult, outcome: CallOutcome | null) {
  const st = get();
  if (st.phase === 'ended' || st.phase === 'idle') return;
  if (st.callId && st.callId === finishedCallId) return;
  finishedCallId = st.callId;
  done(st.callId);
  stopRing();
  if (st.direction === 'out') stopRingingPhone(st.callId, 'ended');
  const durationSec = st.startedAt ? Math.round((Date.now() - st.startedAt) / 1000) : 0;
  set({ phase: 'ended', result, durationSec, videoRequest: null, switching: false });
  // The last signals (hangup / cancel) are already queued on the call's chain; the media can go now.
  release(rt && rt.id === st.callId ? rt : null);
  // Only the caller posts, so each call leaves exactly one line in the chat.
  if (st.direction === 'out' && outcome && st.context?.channel && st.peer) {
    const payload: CallPayload = {
      media: st.media,
      outcome,
      durationSec: outcome === 'completed' ? durationSec : 0,
      callerId: engine.userId,
      calleeId: st.peer.userId,
      ...(st.callId ? { callId: st.callId } : {}),
    };
    engine.sendCard(st.context.channel, CC_CALL, payload).catch((err) => console.warn('[call] summary not sent', err));
  }
  toIdle(result === 'ended' && !durationSec ? 900 : 2400);
}

/** This device stops showing a call that another device (or the other side's quiet cancel) dealt with. */
function dropQuietly(r: Runtime) {
  finishedCallId = r.id;
  done(r.id);
  stopRing();
  release(r);
  toIdle();
}

/**
 * Dev-only test hook for scripts/calls-smoke.mjs: `window.__ccCallDrop = 'end'` swallows the next end signal
 * (hangup / cancel), 'all' swallows every one of them, to prove the call still ends when the end signal is lost
 * (the peer-connection watchdog then ends it).
 */
function testDrop(kind: 'end' | 'all', peek = false): boolean {
  if (!import.meta.env.DEV || typeof window === 'undefined') return false;
  const w = window as unknown as { __ccCallDrop?: 'end' | 'all' | null };
  const drop = w.__ccCallDrop;
  if (!drop) return false;
  if (peek) {
    w.__ccCallDrop = null; // the watchdog is the last line: stop dropping once it fires
    return false;
  }
  if (kind === 'end' && drop === 'end') w.__ccCallDrop = null;
  console.info('[call] test: dropped the end signal');
  return true;
}

// ── Incoming signals ────────────────────────────────────────────────────────
const str = (v: unknown): string | null => (typeof v === 'string' && v ? v : null);

function parseExtra(x: unknown): CallExtra | null {
  return x && typeof x === 'object' && typeof (x as CallExtra).name === 'string' ? (x as CallExtra) : null;
}

function onRing(from: string, id: string, dev: string, d: Record<string, unknown>) {
  const st = get();
  if (rt?.id === id) {
    rt.lastRingAt = Date.now(); // a repeat of the call already on screen
    return;
  }
  if (doneCalls.includes(id)) return; // a late repeat of a call this page already dealt with
  if (busyPhase(st.phase)) {
    const mine = rt;
    const glare = mine?.role === 'caller' && !mine.remoteDev && st.phase === 'outgoing' && st.peer?.userId === from;
    if (!glare) {
      // One call at a time: turn the second one away (the caller sees "busy").
      done(id);
      reply(from, id, 'busy', dev);
      return;
    }
    // We are calling each other. The lower user id stays the caller; the other one takes the incoming call.
    if (mine.rang && engine.userId < from) return;
    console.info(`[call] both sides called at once · dropping my call ${mine.id} for theirs ${id}`);
    if (mine.rang) {
      reply(from, mine.id, 'cancel', null, { reason: 'glare' });
      stopRingingPhone(mine.id, 'ended');
    }
    dropQuietly(mine);
  } else {
    release();
  }
  toIdle();
  const x = parseExtra(d.x);
  const media: CallMedia = d.media === 'video' ? 'video' : 'audio';
  const r = (rt = newRuntime(id, from, 'callee', dev));
  set({
    phase: 'incoming',
    direction: 'in',
    callId: id,
    media,
    camOn: media === 'video',
    micOn: true,
    peer: { userId: from, name: x?.name || from, accent: x?.accent ?? null, trust: x?.trust ?? undefined, sub: x?.sub ?? null },
    context: { channel: x?.ch ? { type: 'group', targetId: x.ch } : null, conversationId: x?.conv ?? null },
  });
  startRing('in');
  void send(r, 'ringing');
  // Ringing never outlives the caller: its `ring` repeats every 2 s, so silence means the cancel was lost.
  const guard = setInterval(() => {
    if (rt !== r || get().phase !== 'incoming') return clearInterval(guard);
    if (Date.now() - r.lastRingAt < RING_SILENCE_MS) return;
    clearInterval(guard);
    console.warn(`[call] the caller went silent · callId ${id}; ending here`);
    finish('missed', null);
  }, 1000);
  later(r, RING_LIMIT_MS, () => {
    if (get().phase !== 'incoming') return;
    console.warn(`[call] still ringing after ${RING_LIMIT_MS / 1000}s · callId ${id}; ending here`);
    finish('missed', null);
  });
  console.info(`[call] incoming ${media} call from ${from} · callId ${id}`);
  if (acceptAsked && Date.now() - acceptAsked < 15_000) void acceptCall();
  acceptAsked = 0;
}

function onSignal(sig: CallSignal) {
  const d = sig.data;
  const from = str(sig.from);
  const t = str(d?.t);
  const id = str(d?.id);
  const dev = str(d?.dev);
  if (!d || d.v !== 1 || !from || !t || !id || !dev) return;
  const to = str(d.to);
  if (to && to !== DEVICE) return; // for another of my tabs / devices
  if (t === 'ring') return onRing(from, id, dev, d);

  const r = rt;
  const st = get();
  if (!r || r.id !== id || r.peerId !== from || st.callId !== id) return; // not the call on this page
  // Once bound, only the bound device speaks for the other side.
  const bound = r.remoteDev === dev;

  switch (t) {
    // ── callee → caller ──
    case 'ringing':
      if (r.role === 'caller' && st.phase === 'outgoing') set({ ringing: true });
      return;
    case 'accept': {
      if (r.role !== 'caller' || st.phase !== 'outgoing' || r.remoteDev) return; // a second device: cancel/answered already told it
      r.remoteDev = dev;
      if (r.ringResend) clearInterval(r.ringResend);
      r.ringResend = null;
      stopRing();
      set({ phase: 'connecting', ringing: false });
      stopRingingPhone(id, 'answered');
      // Their other devices stop ringing.
      void send(r, 'cancel', { reason: 'answered', adev: dev }, null);
      later(r, CONNECT_TIMEOUT_MS, () => {
        if (get().phase === 'connecting') lostConnection(r);
      });
      void startPeerAsCaller(r);
      return;
    }
    case 'decline':
      if (r.role !== 'caller' || st.startedAt || (r.remoteDev && !bound)) return;
      void send(r, 'cancel', { reason: 'declined' }, null);
      finish('declined', 'declined');
      return;
    case 'busy':
      if (r.role !== 'caller' || r.remoteDev || st.phase !== 'outgoing') return;
      void send(r, 'cancel', { reason: 'busy' }, null);
      finish('busy', 'busy');
      return;
    case 'answer':
      if (r.role === 'caller' && bound && str(d.sdp)) void onAnswer(r, d.sdp as string);
      return;

    // ── caller → callee ──
    case 'cancel': {
      if (r.role !== 'callee' || !bound) return;
      const reason = str(d.reason);
      if (reason === 'answered' && d.adev === DEVICE) return; // I am the device that answered
      if (st.startedAt) return; // connected calls end with hangup
      if (testDrop('end')) return;
      if (reason === 'answered' || reason === 'declined' || reason === 'busy' || reason === 'glare') return dropQuietly(r);
      finish('missed', null);
      return;
    }
    case 'offer':
      if (r.role === 'callee' && bound && r.local && str(d.sdp) && (st.phase === 'connecting' || st.phase === 'active')) void onOffer(r, d.sdp as string);
      return;

    // ── both ways ──
    case 'candidate': {
      if (!bound || !Array.isArray(d.c)) return;
      r.queued.push(...(d.c as RTCIceCandidateInit[]).filter((c) => c && typeof c === 'object'));
      void flushCandidates(r);
      return;
    }
    case 'hangup': {
      if (!bound) return;
      if (testDrop('end')) return;
      console.info(`[call] the other side hung up · callId ${id}`);
      if (st.startedAt) return finish('ended', 'completed');
      // Before the call connected: the caller gave up (callee: "Missed"), or the callee closed it after accepting.
      if (r.role === 'callee') return finish('missed', null);
      return finish('ended', 'missed');
    }
    case 'state':
      if (!bound) return;
      set({ remoteMicOff: d.mic === false, remoteCamOff: d.cam === false });
      return;
    case 'switch': {
      const tx = str(d.tx);
      if (!bound || !tx || st.phase !== 'active') return;
      if (d.media !== 'video') {
        // Going down to voice never needs a question.
        if (r.switchTx) endSwitch(r);
        void send(r, 'switch-reply', { tx, ok: true, media: 'audio' });
        void applyMedia(r, 'audio');
        return;
      }
      if (st.media === 'video') {
        void send(r, 'switch-reply', { tx, ok: true, media: 'video' });
        return;
      }
      if (r.switchTx && st.switching) {
        // Both asked for video at the same moment: that is a yes from each.
        const cam = r.pendingCam;
        endSwitch(r, true);
        void send(r, 'switch-reply', { tx, ok: true, media: 'video' });
        void applyMedia(r, 'video', cam);
        return;
      }
      set({ videoRequest: { transactionId: tx } });
      return;
    }
    case 'switch-reply': {
      if (!bound || !r.switchTx || d.tx !== r.switchTx) return;
      const cam = r.pendingCam;
      const media: CallMedia = d.media === 'video' ? 'video' : 'audio';
      if (d.ok === true) {
        endSwitch(r, true);
        void applyMedia(r, media, media === 'video' ? cam : null);
      } else {
        endSwitch(r);
        if (st.media === 'audio') flash('stayed_voice');
      }
      return;
    }
    default:
      return;
  }
}

// Listen as soon as this module loads (engine.ts loads it when the chat stream opens, CallLayer at start-up).
void initCallEngine();
