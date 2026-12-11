# image_playground

A Phoenix LiveView app that exercises the [`elixir-image`](https://github.com/elixir-image) libraries end to end: drop an image, tweak transforms with sliders, and watch five URL grammars (Cloudflare Images, Cloudinary, imgix, ImageKit and IIIF Image API 3.0) and the equivalent `<.image>` / `<.picture>` HEEx update live beside a rendered preview.

The `image_plug` server behind the five endpoints runs in-process, so every URL the playground emits resolves through `image_components` → `image_plug` → `image` (libvips) → `image_vision` (face detection) to a real transformed image. There is no mock backend.

## Features

* **Drag-and-drop upload** — files are content-addressed (SHA-256 plus extension) under `priv/uploads/` or `UPLOAD_DIR`, deduplicated on re-upload, and pruned after 24 hours by `ImagePlayground.Uploads.Cleaner`.

* **One canonical pipeline** — a `%Image.Plug.Pipeline{}` is the source of truth, and every slider and dropdown changes one field of it through `handle_event("update_control", …)`.

* **Five URL projectors** — `Image.Components.URL.{cloudflare,cloudinary,imgix,imagekit,iiif}/2` each emit one URL from the same pipeline. The URL panel shows all five with byte counts and copy buttons; clicking a row switches the live preview to that provider.

* **Live HEEx snippet** — the same pipeline is serialised into an `<Image.Components.image>` (or `<Image.Components.picture>`) call. The snippet is the call that renders the preview above it, so the two cannot drift.

* **Face detection** — `gravity = face` runs `Image.FaceDetection` through `image_plug`'s `Image.Plug.FaceAware` seam. The YuNet ONNX model is downloaded on first use and cached.

* **Vignette and tint, where the grammar allows** — vignette appears only in the Cloudinary URL and tint only in the imgix URL, because those are the only grammars that can carry them.

## Supported Elixir and OTP versions

The playground requires **Elixir 1.20** and **OTP 27** or later; CI runs Elixir 1.20 on OTP 27, 28 and 29.

## Quick start

libvips needs no separate install: `vix` downloads a precompiled libvips with every format the playground uses. Ortex's NIF is built from source, so a [Rust toolchain](https://www.rust-lang.org/tools/install) must be on the `PATH`.

```bash
git clone https://github.com/elixir-image/image_playground.git
```

```bash
cd image_playground
```

`mix setup` fetches the dependencies, all from Hex, and builds the assets:

```bash
mix setup
```

```bash
mix phx.server
```

Then open [localhost:4000](http://localhost:4000).

## Self-hosted Docker

The `Dockerfile` is a multi-stage build from this directory. It installs the Rust toolchain for Ortex's NIF, fetches and compiles every Hex dependency including `image_vision`'s ML stack (Ortex, Nx, EXLA), produces a Mix release and copies it into a `debian:bookworm-slim` image. libvips is not built or installed: `vix` downloads its precompiled NIF and a self-contained precompiled libvips, which ship inside the release and cover every format the playground accepts and emits (JPEG, PNG, GIF, WebP, AVIF).

A cold build takes a few minutes, most of it the Ortex NIF; a cached rebuild finishes in under a minute.

### Prerequisites

* **Docker Desktop 27 or later** — with **at least 6 GB of memory** allocated (Settings → Resources → Memory); 8 GB is comfortable. Less can OOM-kill the daemon during the Ortex NIF build.

### Build

```bash
docker build --progress=plain -t image_playground .
```

### Run

```bash
docker run -d --rm --name image_playground -p 4000:4000 -e SECRET_KEY_BASE="$(openssl rand -base64 64)" -e PHX_HOST=localhost -v "$(pwd)/uploads:/app/priv/uploads" -v "$(pwd)/models:/app/priv/models" -v "$(pwd)/cache:/data/derivatives" image_playground
```

Then open [localhost:4000](http://localhost:4000). The three volumes keep uploads, the face-detection model (downloaded on the first face-gravity request) and rendered responses between container restarts.

### Docker environment variables

| Variable | Default | Purpose |
|---|---|---|
| `SECRET_KEY_BASE` | required | Cookie and session signing key; generate with `openssl rand -base64 64`. |
| `PHX_HOST` | `localhost` | Host part of generated absolute URLs. |
| `PORT` | `4000` | Listen port inside the container. |
| `URL_PORT` | `4000` | Port part of generated URLs; `443` behind a TLS proxy. |
| `URL_SCHEME` | `http` | Scheme of generated URLs; `https` behind TLS. |
| `UPLOAD_DIR` | `/app/priv/uploads` | Upload directory; mount a volume here. |
| `IMAGE_VISION_CACHE_DIR` | unset | Face-detection model cache; mount a volume here. |
| `VIPS_BLOCK_UNTRUSTED` | `1` | Makes libvips refuse its unfuzzed loaders; any value, even `0`, enables it. |
| `IMAGE_CACHE_DIR` | `/data/derivatives` | Render cache; mount a volume here. |
| `IMAGE_CACHE_MAX_BYTES` | `2000000000` | Size image_plug's janitor keeps the render cache under. |

## Deploy to fly.io

`Dockerfile.fly` and `fly.toml` deploy the same build to fly.io's machines runtime, with uploads (`/data/uploads`), the face-detection model (`/data/models`) and the render cache (`/data/derivatives`) on one persistent volume mounted at `/data`.

The default machine is **`shared-cpu-2x`** with **2 GB RAM** and a **3 GB volume**. Auto-stop suspends it when idle, so a lightly used demo costs about $3 a month (machine and volume) at fly.io's late-2025 prices; always-on adds about $5. Resuming from suspend takes 5–10 seconds.

From this directory:

1. Edit `fly.toml` to set `app` and `primary_region` to your own, then create the app without deploying:

   ```bash
   fly launch --no-deploy --copy-config
   ```

2. Set the cookie and session signing key:

   ```bash
   fly secrets set SECRET_KEY_BASE="$(openssl rand -base64 64)"
   ```

3. Create the 3 GB volume in the app's primary region (`syd` in the shipped `fly.toml`):

   ```bash
   fly volumes create image_playground_data --size 3 --region syd
   ```

4. Deploy. A cold build takes a few minutes; later deploys finish in a minute or two from the layer cache:

   ```bash
   fly deploy
   ```

The app is then at `https://<your-app>.fly.dev/`.

### What the fly.toml sets

| Setting | Value | Why |
|---|---|---|
| VM size | `shared-cpu-2x`, 2 GB | Room for libvips bursts and the face-detection model; use 4 GB for heavier traffic. |
| Auto-stop | `suspend` | Suspends when idle and resumes on the next request, faster than `stop`. |
| `min_machines_running` | `0` | Lets the machine suspend; `1` keeps one always on for about $5 a month. |
| Volume `/data` | 3 GB | Uploads, the model and the render cache. |
| Concurrency | soft 100, hard 200 requests | Caps concurrent requests on the machine. |
| `VIPS_BLOCK_UNTRUSTED` | `1` | Makes libvips refuse its unfuzzed loaders for uploaded files. |

### Cost notes

* **Machine** — `shared-cpu-2x`, 2 GB, with auto-stop: about $1–3 a month for a mostly suspended demo, about $8 always on.

* **Volume** — 3 GB at $0.15 per GB-month: about $0.45 a month.

* **Bandwidth** — free up to 100 GB outbound per region per month, more than a demo uses.

* **TLS and IPv4** — shared IPv4 and an automatic Let's Encrypt certificate through fly.io's load balancer, at no extra cost.

Prices change; check [fly.io pricing](https://fly.io/docs/about/pricing/).

## Layout

```text
lib/
  image_playground/
    application.ex          # supervisor: endpoint + Uploads.Cleaner
    uploads.ex              # content-addressed disk store; reads :upload_dir
    uploads/cleaner.ex      # prunes uploads older than 24 hours (GenServer)
  image_playground_web/
    router.ex               # /, /img, /cloudinary, /imgix, /imagekit, /iiif/3
    runtime_image_plug.ex   # wraps Image.Plug: request-time :source_resolver, derivative cache
    endpoint.ex             # plug stack incl. /uploads static
    live/playground_live.ex # the playground LiveView
    components/layouts/*    # root + app layouts (data-theme="dark")
assets/
  css/app.css               # Tailwind + ip-* dark palette tokens
  js/app.js                 # CopyToClipboard hook + LiveSocket boot
config/
  *.exs                     # standard Phoenix config; runtime.exs honours UPLOAD_DIR + IMAGE_VISION_CACHE_DIR
Dockerfile                  # self-hosted build
Dockerfile.fly              # fly.io build: uploads, models and cache on /data
fly.toml                    # fly.io machines config: shared-cpu-2x, auto-stop, 3 GB volume
.dockerignore
```

## Routes

```text
GET  /                            ImagePlaygroundWeb.PlaygroundLive   (the playground UI)
GET  /uploads/<sha>.<ext>         Plug.Static — original uploads (read from UPLOAD_DIR)
GET  /img/cdn-cgi/image/...       Image.Plug — Cloudflare grammar
GET  /cloudinary/<account>/...    Image.Plug — Cloudinary grammar
GET  /imgix/<source>?<query>      Image.Plug — imgix grammar
GET  /imagekit/<endpoint>/tr:...  Image.Plug — ImageKit grammar (endpoint stripped via :endpoint option)
GET  /iiif/3/<id>/<region>/...    Image.Plug — IIIF Image API 3.0 grammar (incl. /info.json)
```

## Architecture notes

The two design decisions that shape everything else:

1. **One canonical pipeline, projected five ways.** A single `%Image.Plug.Pipeline{}` lives in `socket.assigns.pipeline`, and every control event changes one field of it. The URL panel calls the five projectors in `Image.Components.URL` over that pipeline, so the five URLs always describe the same intent, apart from per-grammar gaps: IIIF cannot carry effects, gravity or numeric quality, so its row stays put when those controls move. The HEEx snippet and the live `<.image>` call both use the same `pipeline_to_image_attrs/1`, so the snippet is the call rendering the preview.

2. **Real `image_plug` mounts, no mock.** Each provider is `forward`ed at the outermost path that must stay in `path_info` (`forward "/img"`, not `forward "/cdn-cgi/image"`), because the provider parsers expect their natural prefix there; forwarding at the sub-prefix would strip it and every request would fail with `malformed_url`. Each mount goes through `ImagePlaygroundWeb.RuntimeImagePlug`, which turns on image_plug's derivative cache (`Image.Plug.DerivativeCache.File`, so repeat URLs are answered from disk and its janitor evicts the least recently used) and resolves `:source_resolver` from `ImagePlayground.Uploads.dir/0` on each request. That is needed because `forward` evaluates its options at compile time, which would otherwise bake in the upload directory of the machine that built the release.

The app is the source of truth for the upload directory (`ImagePlayground.Uploads.dir/0`, set by `UPLOAD_DIR`); `Plug.Static` for original uploads and the five `image_plug` source resolvers read it on every request.

## License

Apache License 2.0, matching the rest of the elixir-image libraries; the vendored daisyUI and topbar scripts are MIT. See [LICENSE.md](https://github.com/elixir-image/image_playground/blob/main/LICENSE.md).
