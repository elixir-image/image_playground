# syntax=docker/dockerfile:1.7
#
# image_playground — self-hosted Docker build.
#
# **Build context note**: this Dockerfile expects to be built
# from the *parent* directory containing all four sibling
# libraries — `image`, `image_plug`, `image_vision`,
# `image_playground`, `color` — so the in-tree path overrides
# in `image_playground/mix.exs` resolve. From the parent:
#
#     docker build -f image_playground/Dockerfile -t image_playground .
#
# Two stages:
#
#   1. `builder` — Elixir/Erlang, build deps, Mix release. `vix`
#      downloads its precompiled NIF and a self-contained
#      precompiled libvips, which ship inside the release.
#
#   2. `runtime` — debian-bookworm-slim with the BEAM's runtime
#      libs and the unpacked release. Models for `Image.FaceDetection`
#      are downloaded on first request (or mount
#      `/app/priv/models` to skip).
#
# Run:
#
#     docker run --rm -p 4000:4000 \
#       -e SECRET_KEY_BASE="$(openssl rand -base64 64)" \
#       -e PHX_HOST=localhost \
#       -v $(pwd)/uploads:/app/priv/uploads \
#       image_playground

# ---- Stage 1: builder --------------------------------------------------
FROM hexpm/elixir:1.20.5-erlang-29.2-debian-bookworm-20261123-slim AS builder

ENV MIX_ENV=prod \
    LANG=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive \
    VIX_COMPILATION_MODE=PRECOMPILED_NIF_AND_LIBVIPS

# Build deps for: Ortex, EXLA. libvips needs none: `vix` downloads
# it precompiled.
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential pkg-config curl ca-certificates git unzip cmake \
    && rm -rf /var/lib/apt/lists/*

# Rust toolchain — required by Ortex's Rustler NIF (which embeds
# the ONNX runtime). rustup pulls ~250 MB; cargo lives on $PATH
# via the env var below so subsequent `mix deps.compile` calls
# can find it without sourcing a profile script.
ENV PATH=/root/.cargo/bin:$PATH \
    RUSTUP_HOME=/root/.rustup \
    CARGO_HOME=/root/.cargo

RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --profile minimal \
    && rustc --version && cargo --version

# Copy the four sibling libraries plus the host app. The path
# overrides in `image_playground/mix.exs` look for
# `../<name>/mix.exs`, so the on-disk layout must mirror the
# host's: `/build/image`, `/build/image_plug`, etc., with
# `/build/image_playground` as the working dir.
WORKDIR /build
COPY image            image
COPY image_plug       image_plug
COPY image_vision     image_vision
COPY image_components image_components
COPY color            color
COPY image_playground image_playground

WORKDIR /build/image_playground

RUN mix local.hex --force && mix local.rebar --force \
    && mix deps.get --only prod \
    && mix deps.compile

# Compile the host app FIRST so Phoenix 1.8's colocated-hooks JS
# bundle (`phoenix-colocated/image_playground`) is generated into
# `_build/` before esbuild tries to resolve the import in
# `assets/js/app.js`. `mix release` would otherwise compile the
# app, but only AFTER `mix assets.deploy` has already failed.
RUN mix compile \
    && mix assets.setup --if-missing \
    && mix assets.deploy \
    && mix release --quiet --overwrite

# ---- Stage 2: runtime --------------------------------------------------
FROM debian:bookworm-slim AS runtime

# `VIPS_BLOCK_UNTRUSTED` makes libvips refuse its unfuzzed loaders
# (SVG, PPM, CSV, Radiance, VIPS and others) for uploaded files.
# libvips reads it once, at startup, and only checks that it is
# set: any value, even 0, turns blocking on. Image no longer sets
# it, so it must be in the environment before the BEAM starts.
ENV LANG=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive \
    PORT=4000 \
    PHX_HOST=localhost \
    PHX_SERVER=true \
    UPLOAD_DIR=/app/priv/uploads \
    VIPS_BLOCK_UNTRUSTED=1

# Runtime libs for the BEAM and the NIFs (no -dev packages, no
# build tools). libvips and its codecs ship inside the release,
# in `vix`'s precompiled libvips.
RUN apt-get update && apt-get install -y --no-install-recommends \
      libstdc++6 libtinfo6 libgcc-s1 zlib1g libssl3 libncurses6 \
      ca-certificates curl tini \
    && rm -rf /var/lib/apt/lists/*

# The release.
WORKDIR /app
COPY --from=builder /build/image_playground/_build/prod/rel/image_playground ./

# Volumes: uploads and (optionally) downloaded face-detection models.
RUN mkdir -p /app/priv/uploads /app/priv/models
VOLUME ["/app/priv/uploads", "/app/priv/models"]

EXPOSE 4000
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bin/image_playground", "start"]
