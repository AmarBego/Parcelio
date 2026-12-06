# syntax=docker/dockerfile:1
FROM ghcr.io/plhery/universal-parcel-scraper:0.1509.8@sha256:cce7728432ab12b411bf8dffe203f7eb51b4def2313bd7eb481beaeb8dc8ecf3 AS tracking-data

USER root
RUN node dist/cli/index.js carriers > /carrier-catalog.json

FROM elixir:1.20.5-otp-29-slim AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV MIX_ENV=prod MIX_REBAR3=/usr/local/bin/rebar3
RUN mix local.hex --force

COPY mix.exs mix.lock ./
RUN --mount=type=cache,target=/root/.hex,sharing=locked mix deps.get --only prod
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile
RUN mix assets.setup

COPY lib lib
COPY assets assets
COPY priv priv
COPY --from=tracking-data /carrier-catalog.json priv/carrier-catalog.json
RUN mix assets.deploy
COPY config/runtime.exs config/
COPY rel rel
RUN mix release

FROM debian:trixie-slim AS runtime

USER root
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl libstdc++6 libncurses6 libsctp1 openssl util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 999 --user-group --create-home parcelio \
    && install -d -m 0700 -o parcelio -g parcelio /data /backups /config

WORKDIR /app
COPY --from=build --chown=parcelio:parcelio /app/_build/prod/rel/parcelio/ ./
COPY LICENSE ./LICENSE.parcelio
USER parcelio
ARG SOURCE_REVISION=unknown
ENV PARCELIO_SOURCE_REVISION=${SOURCE_REVISION}
ENV LANG=C.UTF-8 DATABASE_PATH=/data/parcelio.db PHX_SERVER=true PORT=4000 PARCELIO_CONTAINER=1 \
    PARCELIO_CONFIG_DIR=/config RELEASE_DISTRIBUTION=none ERL_CRASH_DUMP=/dev/null
LABEL org.opencontainers.image.licenses="AGPL-3.0-only"
EXPOSE 4000
HEALTHCHECK --interval=10s --timeout=4s --start-period=5m \
  CMD curl --fail --silent --max-time 3 "http://127.0.0.1:$PORT/readyz" || exit 1
CMD ["/app/bin/parcelio-server"]
