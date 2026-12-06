# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# The one place the Node base is named. Both images build from this digest, so a
# moved upstream tag cannot change them; Dependabot proposes digest bumps.
FROM node:22.23-alpine@sha256:4e5e4d771c83a7427bf92fa7706b43a3bb0e0374ff2583319a4af2e46e05e694 AS node-alpine

FROM node-alpine AS base
ENV PNPM_HOME=/pnpm \
    NEXT_TELEMETRY_DISABLED=1 \
    CHECKPOINT_DISABLE=1
WORKDIR /app
# pnpm's version and hash come from packageManager in package.json; corepack
# refuses a download that does not match the hash.
COPY package.json ./
RUN corepack enable && corepack install

FROM base AS manifests
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml prisma.config.ts ./
COPY migrator/package.json migrator/package.json
COPY lib/db-url.ts lib/db-url.ts
COPY prisma/schema.prisma prisma/schema.prisma

FROM manifests AS deps
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    pnpm install --frozen-lockfile --store-dir /pnpm/store

# The migrator runs only `prisma migrate deploy`, so it gets the workspace
# package migrator/ (prisma and dotenv, from the same lockfile) and none of
# the app's dependencies.
FROM base AS migrator-deps
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml ./
COPY migrator/package.json migrator/package.json
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    pnpm --filter migrator deploy --prod --store-dir /pnpm/store /out

FROM base AS builder
COPY --from=deps /app/node_modules ./node_modules
COPY . .
COPY --from=deps /app/prisma/generated ./prisma/generated
RUN pnpm build

# Runtime base for the two shipped images: no npm, corepack or yarn. Neither
# image runs a package manager, and their bundled dependencies (tar,
# cross-spawn, ...) carry most of the CVEs. No `apk upgrade`: Alpine fixes come
# with a new node digest, so a rebuild of a commit stays the same image.
FROM node-alpine AS runtime
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /opt/yarn-* \
 && rm -f /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg
WORKDIR /app

FROM runtime AS migrator
ENV CHECKPOINT_DISABLE=1
COPY --from=migrator-deps /out/node_modules ./node_modules
COPY prisma.config.ts ./
COPY lib/db-url.ts lib/db-url.ts
COPY prisma/schema.prisma prisma/schema.prisma
COPY prisma/migrations prisma/migrations
USER node
CMD ["node_modules/.bin/prisma", "migrate", "deploy"]

FROM runtime AS runner
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    HOSTNAME=0.0.0.0 \
    PORT=3000
COPY --from=builder /app/public ./public
COPY --from=builder /app/.next/standalone ./
COPY --from=builder /app/.next/static ./.next/static
# Mount point for a writable volume when the root filesystem is read-only.
RUN mkdir -p .next/cache && chown node:node .next/cache
USER node
EXPOSE 3000
CMD ["node", "server.js"]
