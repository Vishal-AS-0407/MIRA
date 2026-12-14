# MIRA: one container that runs the API and serves the built web app (port 8787).
# Build:  docker build -t mira .
# Run:    docker run -p 8787:8787 --env-file server/.env -e MONGODB_DB=MIRA mira

# ── 1. Build the web app ────────────────────────────────────────────────────
FROM node:24-bookworm-slim AS build
WORKDIR /app
COPY package.json package-lock.json .npmrc ./
COPY server/package.json server/
COPY web/package.json web/
RUN npm ci --include=dev --no-audit --no-fund --loglevel=error
COPY shared shared
COPY server server
COPY web web
RUN npm run build

# ── 2. Runtime ──────────────────────────────────────────────────────────────
FROM node:24-bookworm-slim
ENV NODE_ENV=production \
    PORT=8787
WORKDIR /app
COPY package.json package-lock.json .npmrc ./
COPY server/package.json server/
COPY web/package.json web/
RUN npm ci --omit=dev --no-audit --no-fund --loglevel=error && npm cache clean --force
COPY shared shared
COPY server server
COPY --from=build /app/web/dist web/dist
# Voice notes, photos and spoken replies. Mount a persistent volume here so they survive redeploys.
RUN mkdir -p server/uploads
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||8787)+'/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["npm", "start"]
