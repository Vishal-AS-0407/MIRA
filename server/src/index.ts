// MIRA API server.
import 'dotenv/config';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { staffGuard } from './staffGuard.js';
import express, { type NextFunction, type Request, type Response, type Router } from 'express';
import cors from 'cors';
import multer from 'multer';
import { cfg, features } from './config.js';
import { connectDb, count } from './db/index.js';
import { seed } from './db/seed.js';
import { chatMode } from './chat.js';
import { uploadsDir } from './voice.js';
import auth from './routes/auth.js';
import onboarding from './routes/onboarding.js';
import mira from './routes/mira.js';
import catalog from './routes/catalog.js';
import business from './routes/business.js';
import voice from './routes/voice.js';
import chatRoutes from './routes/chat.js';
import misc from './routes/misc.js';

const LOCAL_ORIGIN = /^https?:\/\/(localhost|127\.0\.0\.1|\[::1\]|[a-z0-9-]+\.localhost)(:\d+)?$/i;

/** Route modules written by other parts of the team; a missing one is reported, not fatal. */
const EXTERNAL_ROUTES = ['./routes/deals.js', './routes/desk.js', './routes/requirements.js', './push/calls.js'];

async function main() {
  const app = express();
  app.disable('x-powered-by');
  // Trust only the proxy in front of us (Render: one hop), so req.ip can't be set by a client's own X-Forwarded-For.
  app.set('trust proxy', Number(process.env.TRUST_PROXY_HOPS ?? 1));
  app.use(
    cors({
      origin: (origin, cb) => cb(null, !origin || origin === cfg.webUrl || LOCAL_ORIGIN.test(origin)),
      credentials: true,
    }),
  );
  app.use(express.json({ limit: '15mb' }));
  // Staff logins reach only Goods, Mira and Goods conversations, on every route (04 §10.3b).
  app.use('/api', staffGuard);
  app.use('/uploads', express.static(uploadsDir, { maxAge: '7d', fallthrough: false }));

  await connectDb();
  console.log('[db] connected to MongoDB');
  if ((await count('businesses', { is_seed: 1 })) === 0) {
    console.log('[seed] no demo data found, seeding…');
    await seed();
  }
  if (features.supplyChain) {
    const [{ ensureScIndexes }, { ensureTemplates }] = await Promise.all([import('./sc/indexes.js'), import('./sc/templates.js')]);
    await ensureScIndexes();
    await ensureTemplates();
    // Public statement pages (/l/:token) and their form posts: no login, before the API and the SPA fallback.
    app.use((await import('./sc/statement.js')).publicRouter);
    app.use('/api', (await import('./sc/files.js')).default);
    app.use('/api', (await import('./sc/routes.js')).default);
    (await import('./sc/goodsChat.js')).startCardTicker();
    console.log('[sc] supply-chain module on (per-business flag)');
  }

  for (const r of [misc, auth, onboarding, mira, catalog, business, voice, chatRoutes]) app.use('/api', r);
  for (const path of EXTERNAL_ROUTES) {
    try {
      const mod = (await import(path)) as { default?: Router };
      if (mod.default) app.use('/api', mod.default);
      else console.error(`[routes] ${path} has no default export Router`);
    } catch (err) {
      console.error(`[routes] could not load ${path}:`, (err as Error).message);
    }
  }

  app.use('/api', (_req, res) => res.status(404).json({ error: 'Not found' }));

  // Production: serve the built web app (web/dist) from the same origin, with SPA fallback.
  const webDist = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../web/dist');
  if (fs.existsSync(path.join(webDist, 'index.html'))) {
    // The service worker script must always be revalidated, so a new build's worker is picked up on the next visit.
    app.get('/sw.js', (_req, res) => {
      res.set({ 'Cache-Control': 'no-cache', 'Content-Type': 'text/javascript; charset=utf-8' });
      res.sendFile(path.join(webDist, 'sw.js'), (err) => { if (err && !res.headersSent) res.status(404).end(); });
    });
    app.use(express.static(webDist, { maxAge: '1h', index: false }));
    app.get(/^\/(?!api\/|uploads\/).*/, (_req, res) => res.sendFile(path.join(webDist, 'index.html')));
    console.log('[web] serving built app from web/dist');
  }
  // Body-parser / multer / static errors → friendly JSON.
  app.use((err: any, req: Request, res: Response, _next: NextFunction) => {
    if (res.headersSent) return;
    if (err instanceof multer.MulterError) {
      const msg = err.code === 'LIMIT_FILE_SIZE' ? 'That file is too large (max 15 MB).' : err.code === 'LIMIT_FILE_COUNT' ? 'Too many files (max 12).' : 'Upload failed.';
      return res.status(400).json({ error: msg });
    }
    if (err?.type === 'entity.too.large') return res.status(413).json({ error: 'That request is too large.' });
    if (err?.type === 'entity.parse.failed') return res.status(400).json({ error: 'Invalid JSON.' });
    if (err?.status === 404 || err?.statusCode === 404) return res.status(404).json({ error: 'Not found' });
    console.error('[server error]', req.method, req.path, err);
    res.status(500).json({ error: 'Something went wrong. Please try again.' });
  });

  app.listen(cfg.port, () => {
    console.log(`[server] MIRA API on http://localhost:${cfg.port} · chat=${chatMode()} · llm=${features.llm} · sarvam=${features.sarvam}`);
  });
}

main().catch((err) => {
  console.error('[server] failed to start:', err?.message ?? err);
  process.exit(1);
});
