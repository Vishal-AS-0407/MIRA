// /embed/call: the web call layer hosted inside the Flutter app's WebView (the phone reuses the browser's WebRTC
// calls, see mobile/README.md → Calls). The page draws nothing of its own: App mounts ChatConnection (MIRA's chat
// stream, which also carries the call signals) and CallLayer for every route, and this route only adds the bridge.
//
// Flutter → page (WebViewController.runJavaScript):
//   ccEmbed.signIn(token)              use the app's session token, load /api/me, connect chat + calls
//   ccEmbed.call(json)                 {peer: CallPeer, media: 'audio'|'video', channelId?, conversationId?}
//   ccEmbed.hangUp()                   end / decline / close whatever is on screen
//   ccEmbed.accept()                   answer the ringing call (the user already tapped Accept on the phone's own
//                                      call screen, shown from a push while the app was closed)
//   ccEmbed.signOut()
// Page → Flutter (JavaScript channel `CCCall`, one JSON string per message):
//   {type:'ready'} once the bridge exists · {type:'chat', state} when the chat connection changes
//   {type:'call', phase, media, direction, availability, conversationId} on every call state change
//   {type:'open', conversationId} after the callee accepts (the app opens that deal chat)
import { useEffect } from 'react';
import { engine } from '../chat/engine';
import { useSession } from '../store/session';
import { acceptCall, hangUp, startCall, useCallStore, type CallMedia, type CallPeer } from './service';

declare global {
  interface Window {
    CCCall?: { postMessage: (msg: string) => void };
    ccEmbed?: Record<string, (arg?: string) => unknown>;
  }
}

/** True inside the Flutter app's call WebView. */
export function isEmbed(): boolean {
  return typeof location !== 'undefined' && location.pathname.startsWith('/embed/');
}

export function postToApp(msg: Record<string, unknown>) {
  try {
    window.CCCall?.postMessage(JSON.stringify(msg));
  } catch {
    /* not inside the app */
  }
}

interface CallRequest {
  peer: CallPeer;
  media: CallMedia;
  channelId?: string | null;
  conversationId?: string | null;
}

export function EmbedCall() {
  useEffect(() => {
    document.body.style.background = 'transparent';
    window.ccEmbed = {
      signIn: async (token?: string) => {
        if (!token) return false;
        const s = useSession.getState();
        if (s.token !== token) s.setSession({ token });
        await useSession.getState().refresh();
        return Boolean(useSession.getState().user);
      },
      call: async (json?: string) => {
        const r = JSON.parse(json || '{}') as CallRequest;
        if (!r.peer?.userId) return false;
        await engine.connect().catch(() => undefined);
        await startCall(r.peer, r.media === 'video' ? 'video' : 'audio', {
          channel: r.channelId ? { type: 'group', targetId: r.channelId } : null,
          conversationId: r.conversationId ?? null,
        });
        return true;
      },
      hangUp: () => hangUp(),
      accept: () => acceptCall(),
      signOut: async () => {
        await engine.disconnect();
        useSession.getState().logout();
      },
    };

    let last = '';
    const report = () => {
      const st = useCallStore.getState();
      const msg = {
        type: 'call',
        phase: st.phase,
        media: st.media,
        direction: st.direction,
        availability: st.availability,
        conversationId: st.context?.conversationId ?? null,
      };
      const key = JSON.stringify(msg);
      if (key !== last) postToApp(msg);
      last = key;
    };
    const offCall = useCallStore.subscribe(report);
    let chatState = '';
    const timer = setInterval(() => {
      if (engine.state !== chatState) postToApp({ type: 'chat', state: (chatState = engine.state) });
    }, 500);
    postToApp({ type: 'ready' });
    report();
    return () => {
      offCall();
      clearInterval(timer);
      delete window.ccEmbed;
    };
  }, []);
  return null;
}
