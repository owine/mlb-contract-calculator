# Multi-stage build for MLB Contract Calculator
# Compatible with Raspberry Pi (ARM architecture)

# Build stage
FROM node:26.13.1-alpine@sha256:6bd9ab43c0ec0190ca7b2d193906cb8b7edf6e7f4afa43ddeccd6452710bffb5 AS builder

WORKDIR /app

# Install pnpm from npm. Node 25+ no longer bundles Corepack, so npm (still
# bundled) is the dependency-free way to get it. The version must match
# package.json "packageManager" exactly, otherwise pnpm would try to switch
# to the pinned version at runtime. The shared Renovate preset tracks the
# PNPM_VERSION build arg in lockstep with packageManager (toolchain-versions).
# --ignore-scripts: .npmrc (ignore-scripts=true) is not copied in yet, so set
# it explicitly. pnpm supports script-less installs (its placeholder bins run
# through Node), which is also how Corepack ran it.
# renovate: datasource=npm depName=pnpm
ARG PNPM_VERSION=12.23.0
RUN npm install -g pnpm@$PNPM_VERSION --ignore-scripts

# Copy manifests, lockfile, and policy files first so the install layer stays
# cached when only source changes. .npmrc (engine-strict, ignore-scripts) and
# pnpm-workspace.yaml (preferFrozenLockfile, allowBuilds) apply the same
# supply-chain posture inside the image build.
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc ./

# Install dependencies from the frozen lockfile
RUN pnpm install --frozen-lockfile

# Copy source code
COPY . .

# Build the application
RUN pnpm run build

# Production stage. Plain Alpine plus nginx: the image only serves the static
# dist/ output, so it carries no Node runtime (and no npm, whose bundled
# dependencies were most of the old image's scanner findings). Named so
# publish.yml can exclude it from the build cache (see no-cache-filters there).
FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS runtime

# Package versions are pinned to Alpine 3.24 repository versions; Renovate
# extracts these pins natively (datasource `apk`) against the registryUrls
# branch in renovate.json, and bumps them together in one `alpine packages` PR.
# - nginx: the server. The two modules come from the same source package, so
#   all three always move in lockstep.
# - nginx-mod-http-brotli: serve compressed with brotli as well as gzip.
# - nginx-mod-http-headers-more: clears the Server header (serve sent none).
# - zlib, libssl3, libcrypto3: already in the base image, and nginx links all
#   three. Pinned so the 3.24 repository's fixes (zlib 1.4-r0 for
#   CVE-2026-4738, openssl 3.5.9-r1) are installed without waiting for a new
#   alpine:3.24.x image; apk won't upgrade a package the base already has on
#   its own. Drop each pin once the base image ships that build or newer.
RUN apk add --no-cache \
    nginx=1.30.8-r0 \
    nginx-mod-http-brotli=1.30.8-r0 \
    nginx-mod-http-headers-more=1.30.8-r0 \
    zlib=1.4-r0 \
    libssl3=3.5.9-r1 \
    libcrypto3=3.5.9-r1 && \
    nginx -v

# Unprivileged runtime user. UID/GID 1000, the same as the old image's `node`
# user, so a deployment that sets --user or owns files by UID keeps working.
RUN addgroup -g 1000 web && \
    adduser -D -H -u 1000 -G web -s /sbin/nologin web

WORKDIR /app

# Copy built files from builder stage
COPY --from=builder /app/dist ./dist

# Server config: SPA fallback, cleanUrls redirects, compression, and the
# response headers (CSP, nosniff, frame denial). Outside dist/, so it is never
# itself served.
COPY nginx.conf /etc/nginx/nginx.conf

# Drop root. Numeric, so Kubernetes runAsNonRoot can verify it without reading
# /etc/passwd. Copied files stay root-owned and world-readable, so the server
# can read but not modify them; nginx keeps its pid and temp files in /tmp.
USER 1000:1000

# Fail the build, not the container, on a config error. Runs after USER on
# purpose: it then also catches a path the runtime user can't write, and the
# pid file and temp dirs `nginx -t` creates are never root-owned (as root it
# left a /tmp/nginx.pid that UID 1000 can't reopen in the sticky /tmp, and the
# container failed to start). They are removed in the same layer anyway, so
# the image ships an empty /tmp.
RUN nginx -t -q -e stderr && rm -rf /tmp/nginx.pid /tmp/nginx_*

EXPOSE 3000

# SIGQUIT is nginx's graceful shutdown (finish in-flight requests); SIGTERM,
# Docker's default, is its fast shutdown.
STOPSIGNAL SIGQUIT

# -e stderr: nginx opens its compiled-in error log before it reads the config,
# and that path is not writable by an unprivileged user.
CMD ["nginx", "-e", "stderr", "-g", "daemon off;"]
