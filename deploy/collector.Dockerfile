# Collector image. Build from the repo root:
#   docker build -f deploy/collector.Dockerfile -t fahp-collector .

FROM node:22-bookworm-slim AS build
WORKDIR /repo
RUN corepack enable && corepack prepare pnpm@10.34.9 --activate
COPY pnpm-lock.yaml pnpm-workspace.yaml package.json ./
COPY packages/shared/package.json packages/shared/
COPY packages/collector/package.json packages/collector/
COPY packages/sync/package.json packages/sync/
RUN pnpm install --frozen-lockfile --filter @fahp/collector...
COPY tsconfig.base.json ./
COPY packages/shared packages/shared
COPY packages/collector packages/collector
RUN pnpm --filter @fahp/collector build
# Runtime needs only the bundle plus better-sqlite3 (native), pinned to the lockfile's version.
RUN node -e "const v=require('./packages/collector/node_modules/better-sqlite3/package.json').version; \
  require('fs').writeFileSync('/runtime-package.json', JSON.stringify({type:'module',dependencies:{'better-sqlite3':v}}))"

FROM node:22-bookworm-slim AS deps
WORKDIR /app
COPY --from=build /runtime-package.json ./package.json
RUN npm install --omit=dev --no-audit --no-fund

FROM node:22-bookworm-slim
ENV NODE_ENV=production DB_PATH=/data/fahp.sqlite OUTPUT_DIR=/data/out BACKUP_DIR=/data/backups PORT=8080
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY --from=deps /app/package.json ./package.json
COPY --from=build /repo/packages/collector/dist ./dist
RUN mkdir -p /data && chown node:node /data
USER node
VOLUME ["/data"]
EXPOSE 8080
HEALTHCHECK --interval=5m --timeout=5s --start-period=2m \
  CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||8080)+'/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["node", "--enable-source-maps", "dist/main.js"]
