// Mira chat notify path: the client sends the message through /api/chat/send, then tells us here.
import { Router } from 'express';
import { bump, claim } from '../db/index.js';
import { getUser } from '../biz.js';
import { miraTurn, miraWelcome, resetSession } from '../mira.js';
import { h, HttpError, requireAuth, type AuthedRequest } from '../util.js';

const router = Router();

router.post(
  '/mira/turn',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    const { text, chipId, messageId } = req.body ?? {};
    const input = {
      text: typeof text === 'string' ? text.trim().slice(0, 2000) : undefined,
      chipId: typeof chipId === 'string' ? chipId.slice(0, 120) : undefined,
    };
    if (!input.text && !input.chipId) throw new HttpError(400, 'Say or tap something first.');
    // The production webhook may deliver the same message; whoever claims it first answers.
    if (typeof messageId === 'string' && messageId && !(await claim(`msg:${messageId}`))) return res.json({ ok: true, deduped: true });
    const user = await getUser(req.uid);
    void bump('messages');
    await miraTurn(user, input);
    res.json({ ok: true });
  }),
);

router.post(
  '/mira/welcome',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    await miraWelcome(await getUser(req.uid));
    res.json({ ok: true });
  }),
);

router.post(
  '/mira/reset',
  requireAuth,
  h(async (req: AuthedRequest, res) => {
    await resetSession(req.uid);
    res.json({ ok: true });
  }),
);

export default router;
