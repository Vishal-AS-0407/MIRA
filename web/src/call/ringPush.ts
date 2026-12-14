// Wakes the callee's phone when a call starts: the server sends a push (FCM / APNs VoIP) to their devices, and the
// phone shows its own incoming-call screen even when the app is closed (server/src/push/calls.ts). Once the call is
// answered or over, the push is withdrawn so other devices stop ringing. Best effort: a failed request never
// affects the call itself, which runs over WebRTC and MIRA's own signalling (service.ts).
import { api } from '../lib/api';
import type { CallMedia } from './service';

interface Ringing {
  callId: string;
  conversationId: string;
  toUserId: string;
  media: CallMedia;
}

let ringing: Ringing | null = null;

/** The call to [toUserId] in [conversationId] has started ringing. */
export function ringPhone(r: Ringing) {
  ringing = r;
  void api.post('/api/calls/ring', r).catch((e) => console.info('[call] ring push not sent:', (e as Error)?.message));
}

/** The call was answered (anywhere) or ended: take the phone's call screen away. Sent once per call. */
export function stopRingingPhone(callId: string | null, reason: 'answered' | 'ended') {
  const r = ringing;
  if (!r || (callId && r.callId !== callId)) return;
  ringing = null;
  void api.post('/api/calls/cancel', { ...r, reason }).catch(() => undefined);
}
