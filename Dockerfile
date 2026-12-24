ARG ELIXIR_VERSION=1.19.5
ARG OTP_VERSION=28.3.3
ARG DEBIAN_VERSION=bookworm-20260824-slim

FROM hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION} AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod

COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY assets assets
RUN mix compile --warnings-as-errors
RUN mix assets.deploy

COPY config/runtime.exs config/
COPY rel rel
RUN mix release

FROM debian:${DEBIAN_VERSION} AS runtime

ARG SIEGFRIED_VERSION=1.11.8
ARG SIEGFRIED_SHA256=667a61c80a9e0249b54c463c63d6a87b2c1da75f3e0dc126e648f15663d43ae9

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates curl ffmpeg lbzip2 libarchive-tools libncurses6 libstdc++6 \
       libvips-tools openssl poppler-utils tesseract-ocr tesseract-ocr-eng \
    && curl -fsSL -o /tmp/siegfried.deb \
       "https://github.com/richardlehane/siegfried/releases/download/v${SIEGFRIED_VERSION}/siegfried_${SIEGFRIED_VERSION}-1_amd64.deb" \
    && echo "${SIEGFRIED_SHA256}  /tmp/siegfried.deb" | sha256sum -c - \
    && apt-get install -y --no-install-recommends /tmp/siegfried.deb \
    && rm /tmp/siegfried.deb \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --uid 1000 --create-home pluteus \
    && mkdir -p /data/storage /data/inbox /data/corpora \
    && chown -R pluteus:pluteus /data

ENV LANG=C.UTF-8 \
    PHX_SERVER=true \
    PORT=4000 \
    RELEASE_DISTRIBUTION=none \
    STORAGE_ROOT=/data/storage \
    INBOX=/data/inbox \
    CORPUS_DIRECTORY=/data/corpora

WORKDIR /app

COPY --from=build --chown=pluteus:pluteus /app/_build/prod/rel/pluteus ./

USER pluteus

VOLUME ["/data/storage", "/data/inbox", "/data/corpora"]

EXPOSE 4000

HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
  CMD curl -fsS "http://localhost:${PORT}/auth/signed-out" > /dev/null || exit 1

CMD ["bin/serve"]
