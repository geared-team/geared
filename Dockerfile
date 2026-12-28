# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the builder image
#     E.g.: docker.io/hexpm/elixir:1.20.5-erlang-29.2.1-debian-trixie-20261218-slim
#   - https://hub.docker.com/_/debian/tags?name=trixie-20261218-slim - for the runner image
#     E.g.: docker.io/debian:trixie-20261218-slim
#
# Find builder and runner images on Docker Hub or on Hex's Build Server (Bob).
# We recommend using Bob's Web UI to find recent tags:
#
#   - https://bob.hex.pm/docker?repo=hexpm/elixir&os=debian&sort=elixir_version,erlang_version,os_version
#
# We suggest using the same Debian version for both the builder and runner images.
#
# We suggest Debian/Ubuntu instead of Alpine to avoid production compatibility issues
# (such as DNS resolution failures, and dynamically linked NIFs/precompiled binaries).
#
# For finding packages in Debian, search on https://packages.debian.org/.

ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=29.2.1
ARG DEBIAN_VERSION=trixie-20261218-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="docker.io/debian:${DEBIAN_VERSION}"

ARG GEARED_EDITION=community
FROM ${BUILDER_IMAGE} AS dependencies

# install build dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git \
  && rm -rf /var/lib/apt/lists/*

# prepare build dir
WORKDIR /app

# install hex + rebar
RUN mix local.hex --force \
  && mix local.rebar --force

# set build ENV
ARG GEARED_EDITION
ENV GEARED_EDITION=${GEARED_EDITION} MIX_ENV="prod"

# install mix dependencies
COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

RUN mix assets.setup

# The deploy job of CI puts the Geared client binaries and latest.json from
# the pinned release of geared-team/geared-cli in priv/client, and the
# server serves them at /install.sh and /client/. A build without them works
# too: the Setup page then shows the manual steps. The Setup page reads the
# OpenCode plugin in priv/opencode at compile time.
COPY priv priv

FROM dependencies AS community

FROM dependencies AS cloud
COPY cloud/lib cloud/lib
COPY cloud/priv cloud/priv
COPY cloud/LICENSE cloud/LICENSE

FROM ${GEARED_EDITION} AS builder
COPY lib lib

# Compile the release
RUN mix compile

COPY assets assets

# compile assets
RUN mix assets.deploy

# Changes to config/runtime.exs don't require recompiling the code
COPY config/runtime.exs config/

COPY LICENSE NOTICE ./
COPY rel rel
RUN mix release --path /app/release
COPY scripts/beam-sbom.exs scripts/browser-sbom.exs scripts/
COPY scripts/licenses/ scripts/licenses/
COPY scripts/browser-licenses/ scripts/browser-licenses/
RUN if [ "$GEARED_EDITION" = community ]; then \
      set -eu; \
      set -- /app/release/lib/geared-*/priv; \
      dest="$1/distribution"; \
      mkdir "$dest"; \
      cp LICENSE NOTICE "$dest/"; \
      elixir scripts/beam-sbom.exs /app/release "$dest"; \
      elixir scripts/browser-sbom.exs "$dest"; \
      if [ -f "$1/client/CLI-LICENSE" ]; then \
        ln "$1/client/CLI-LICENSE" "$1"/client/*.cdx.json "$1"/client/*.NOTICES.txt "$dest/"; \
      fi; \
    fi

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE} AS final

RUN apt-get update \
  && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 locales ca-certificates curl postgresql-client-17 \
     libzstd1 login.defs passwd libsctp1 \
  && rm -rf /var/lib/apt/lists/*

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
  && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

# Geared keeps its secret key here when SECRET_KEY_BASE is not set. Mount a
# volume on this folder, so the key stays after the container is removed.
RUN install -d -m 0700 -o nobody /var/lib/geared

# set runner ENV
ENV MIX_ENV="prod"
ENV GEARED_DATA_DIR=/var/lib/geared
ARG GEARED_PUBLIC_RELEASE=false
ENV GEARED_PUBLIC_RELEASE=${GEARED_PUBLIC_RELEASE}

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /app/release ./

USER nobody

# If using an environment that doesn't automatically reap zombie processes, it is
# advised to add an init process such as tini via `apt-get install`
# above and adding an entrypoint. See https://github.com/krallin/tini for details
# ENTRYPOINT ["/tini", "--"]

CMD ["/app/bin/server"]
