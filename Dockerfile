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
#   1. `builder` — Elixir/Erlang, build deps, libvips compiled
#      from source against libheif (with libaom for AVIF), Mix
#      release.
#
#   2. `runtime` — debian-bookworm-slim with libvips runtime libs
#      and the unpacked release. Models for `Image.FaceDetection`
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
    VIPS_VERSION=8.16.0

# Build deps for: libvips (with libheif/libaom for AVIF), Ortex, EXLA.
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential pkg-config curl ca-certificates git unzip cmake \
      meson ninja-build python3 \
      libglib2.0-dev libexpat1-dev libjpeg-dev libpng-dev libwebp-dev \
      libtiff-dev libgif-dev libexif-dev liblcms2-dev libfftw3-dev \
      libpoppler-glib-dev libgsf-1-dev liborc-0.4-dev libimagequant-dev \
      libheif-dev libaom-dev libde265-dev libx265-dev \
      librsvg2-dev libcfitsio-dev libmatio-dev \
      libopenslide-dev libpango1.0-dev \
    && rm -rf /var/lib/apt/lists/*

# Note: bookworm's libheif1 links libaom + libde265 directly,
# so the per-codec `libheif-plugin-*` packages (which only exist
# on Debian trixie+) are not needed here. AVIF encode/decode is
# available via the libheif-dev + libaom-dev pair above.

# Rust toolchain — required by Ortex's Rustler NIF (which embeds
# the ONNX runtime). rustup pulls ~250 MB; cargo lives on $PATH
# via the env var below so subsequent `mix deps.compile` calls
# can find it without sourcing a profile script.
ENV PATH=/root/.cargo/bin:$PATH \
    RUSTUP_HOME=/root/.rustup \
    CARGO_HOME=/root/.cargo

RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --profile minimal \
    && rustc --version && cargo --version

# Build libvips from source so we get the full feature surface
# (the bookworm package is older and HEIF/AVIF detection is patchy).
RUN curl -fsSL https://github.com/libvips/libvips/releases/download/v${VIPS_VERSION}/vips-${VIPS_VERSION}.tar.xz \
      | tar -xJf - -C /tmp \
    && cd /tmp/vips-${VIPS_VERSION} \
    && meson setup build --prefix=/usr --buildtype=release -Ddeprecated=false \
    && cd build \
    # Cap parallelism — the unbounded `nproc` build crashed Docker
    # Desktop (OOM) on first attempt. 2 jobs is conservative
    # but compiles in ~5 min and stays under 4 GB peak RSS.
    && ninja -j2 \
    && ninja install \
    && ldconfig \
    && rm -rf /tmp/vips-${VIPS_VERSION}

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

ENV LANG=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive \
    PORT=4000 \
    PHX_HOST=localhost \
    PHX_SERVER=true \
    UPLOAD_DIR=/app/priv/uploads

# Runtime libs only (no -dev packages, no build tools).
RUN apt-get update && apt-get install -y --no-install-recommends \
      libstdc++6 libtinfo6 libgcc-s1 zlib1g libssl3 libncurses6 \
      libglib2.0-0 libexpat1 libjpeg62-turbo libpng16-16 libwebp7 \
      libtiff6 libgif7 libexif12 liblcms2-2 libfftw3-double3 \
      libpoppler-glib8 libgsf-1-114 liborc-0.4-0 libimagequant0 \
      libheif1 libaom3 libde265-0 libx265-199 \
      librsvg2-2 libcfitsio10 libmatio11 libopenslide0 libpango-1.0-0 \
      ca-certificates curl tini \
    && rm -rf /var/lib/apt/lists/*

# Bring in libvips compiled in the builder stage.
COPY --from=builder /usr/lib/libvips* /usr/lib/
COPY --from=builder /usr/lib/pkgconfig/vips* /usr/lib/pkgconfig/
COPY --from=builder /usr/include/vips /usr/include/vips
COPY --from=builder /usr/bin/vips* /usr/bin/
RUN ldconfig

# The release.
WORKDIR /app
COPY --from=builder /build/image_playground/_build/prod/rel/image_playground ./

# Volumes: uploads and (optionally) downloaded face-detection models.
RUN mkdir -p /app/priv/uploads /app/priv/models
VOLUME ["/app/priv/uploads", "/app/priv/models"]

EXPOSE 4000
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bin/image_playground", "start"]
