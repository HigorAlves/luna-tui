# The machine itself, for `docker compose up`. Stages still run as sibling containers
# through the host's Docker socket, so the image needs the docker CLI, git and gh.
# Build context is the repo root. Two stages: `build` bundles apps/machine/src and the layer packages (contracts, domain, application,
# adapters, from their source) into dist/main.mjs with tsdown; the final stage holds that bundle and the npm dependencies it leaves external.
# trixie, not bookworm: the ui-designer helper's pick (git merge-tree --write-tree --merge-base) needs git 2.40 or newer; bookworm has 2.39, trixie 2.47.
ARG PNPM_VERSION=12.14.0

FROM node:24-trixie-slim AS build
ARG PNPM_VERSION
RUN npm install -g "pnpm@${PNPM_VERSION}"
WORKDIR /app
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml .pnpmfile.cjs ./
# The shared tsconfig/vitest/tsdown presets: machine's tsconfig and tsdown config extend them, so they are linked workspace packages.
COPY config config
COPY packages/contracts/package.json packages/contracts/
COPY packages/domain/package.json packages/domain/
COPY packages/application/package.json packages/application/
COPY packages/adapters/package.json packages/adapters/
# The test helpers are a dev-only workspace package the layer packages and the machine list; the frozen install needs its manifest, not its source.
COPY packages/testing/package.json packages/testing/
COPY apps/machine/package.json apps/machine/
RUN pnpm install --frozen-lockfile --filter @hardness/machine...

COPY packages/contracts packages/contracts
COPY packages/domain packages/domain
COPY packages/application packages/application
COPY packages/adapters packages/adapters
COPY apps/machine/src apps/machine/src
# The timeline rules the video stage checks on the host are the video tools' own pure library; the bundle carries them.
COPY apps/machine/runner-video/tools/lib apps/machine/runner-video/tools/lib
COPY apps/machine/tsconfig.json apps/machine/tsdown.config.ts apps/machine/
RUN pnpm --filter @hardness/machine build

FROM node:24-trixie-slim

ARG GH_VERSION=2.63.2
ARG PNPM_VERSION

COPY apps/machine/runner/fetch-release.sh /tmp/fetch-release.sh
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates curl \
 && arch="$(dpkg --print-architecture)" \
 && sh /tmp/fetch-release.sh cli/cli "v${GH_VERSION}" "gh_${GH_VERSION}_linux_${arch}.tar.gz" /tmp/gh.tar.gz \
 && tar -xzf /tmp/gh.tar.gz -C /usr/local --strip-components=1 "gh_${GH_VERSION}_linux_${arch}/bin/gh" && rm /tmp/gh.tar.gz \
 && gh --version \
 && rm -rf /var/lib/apt/lists/* \
 && npm install -g "pnpm@${PNPM_VERSION}"

COPY --from=docker:29-cli /usr/local/bin/docker /usr/local/bin/docker
# A repository's own image (a devcontainer Dockerfile, a base's layer) is built with `docker build --progress`, which only BuildKit's buildx plugin knows.
COPY --from=docker:29-cli /usr/local/libexec/docker/cli-plugins/docker-buildx /usr/local/libexec/docker/cli-plugins/docker-buildx

WORKDIR /app
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml .pnpmfile.cjs ./
COPY config config
COPY packages/contracts/package.json packages/contracts/
COPY packages/domain/package.json packages/domain/
COPY packages/application/package.json packages/application/
COPY packages/adapters/package.json packages/adapters/
COPY packages/testing/package.json packages/testing/
COPY apps/machine/package.json apps/machine/
# Only what the bundle leaves external: the npm dependencies of the machine and of the layer packages.
RUN pnpm install --frozen-lockfile --prod --filter @hardness/machine...

COPY --from=build /app/apps/machine/dist apps/machine/dist
# Git's credential helper at a fixed path, which compose.yaml names (GIT_CONFIG_VALUE_7), so nothing depends on where the sources were.
COPY --from=build /app/apps/machine/dist/credential-helper.mjs /opt/luna/credential-helper.mjs

WORKDIR /app/apps/machine
ENV MACHINE_HOST=0.0.0.0
EXPOSE 4317
CMD ["node", "dist/main.mjs"]
