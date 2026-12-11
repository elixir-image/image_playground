# TODO

Work on the playground: the move to Image 1.0, then the cleanup the 2026-12-11 review found. The review is in the session notes, not in this repository; the items below carry what matters.

## Blocked

* [ ] **Widen `image_vision` to `~> 0.6`** — it is held at `~> 0.5.0` because 0.6 returns `{:ok, faces}` from `Image.FaceDetection.detect/1`, which image_plug 0.4.0's `face_aware.ex` does not handle. Blocked on an image_plug release that handles it.

* [ ] **Visible error placeholder in development** — with untrusted loaders blocked, image_plug's error image (drawn from SVG) falls back to a 1×1 transparent PNG; the `x-image-plug-error` header and the log still report the error. Blocked on image_plug 0.4.1, which draws the placeholder with `Image.Text` instead; 0.4.1 itself waits on `image` 1.1.0.

* [ ] **Corner gravities on the Cloudflare route** — `north_east`, `north_west`, `south_east` and `south_west` render image_plug's error placeholder through `/img`, because image_components 0.3.0 writes them as `gravity=north_east`, which the Cloudflare grammar lacks; add them to the render test's `@control_values` once fixed. Blocked on an image_components release that projects them as coordinates (`1x0` and the rest).

* [ ] **`lazy_html` 0.1.16** — 0.1.14 and later need `fine ~> 0.2`, which EXLA 0.13 cannot build with. Blocked on an ortex release that allows Nx 1.0, and so EXLA 1.1.

* [ ] **Replace `DiskCache` with image_plug's derivative cache** — `Image.Plug.DerivativeCache.File` on `/data/cache` with `:max_bytes` sized for the shared 3 GB volume; it evicts, which `DiskCache` does not, so `DiskCache` can fill the volume. Blocked on image_plug 0.4.1, whose ETag includes the library versions, so renders made before an upgrade are not served after it.

## Done

* [x] **`DiskCache` stops caching errors** — responses with `x-image-plug-error` or `cache-control: no-store`/`private` are not stored, and entries live under `v2/` so earlier, possibly poisoned ones are never read. 2026-12-11.

* [x] **Untrusted loaders blocked everywhere** — `ImagePlayground.Application.start/2` calls `Vix.Vips.block_untrusted_set(true)` and refuses to start if it fails, covering `mix phx.server` and the tests. 2026-12-11.

* [x] **OTP 29 SCTP notice** — both Dockerfiles install `libsctp1`, so the release starts without the socket NIF's warning. 2026-12-11.

* [x] **Image 1.0** — `image` 1.0, `image_plug` 0.4, `image_components` 0.3, `image_vision` 0.5; `color`, Nx, EXLA, `req`, `nx_image`, `scholar` and the `fine` cap are no longer direct dependencies. 2026-12-11.

* [x] **Outdated dependencies** — Phoenix 1.8.18, LiveView 1.2, bandit 1.15, req 0.7, tailwind 0.5, dns_cluster 0.3; esbuild 0.28.2 and Tailwind 4.3.5 binaries. 2026-12-11.

* [x] **House style** — block-form `def`s and `if`s, `options`, multi-line pipelines, full variable names, no `rescue` in `DiskCache`, list emptiness by shape. 2026-12-11.

* [x] **Upload storage errors** — `Uploads.store/2`, `store_path/2` and `cleanup/1` return `{:error, %File.Error{}}`; writes are atomic, and the LiveView shows a failed store. 2026-12-11.

* [x] **Crafted control events** — a malformed tint, or a list or map sent for any control, no longer crashes the LiveView; tint accepts only `#rrggbb`. 2026-12-11.

* [x] **README, licence and Dockerfile** — README in the house style with current setup; `LICENSE.md` with the vendored daisyUI and topbar licences; the self-hosted `Dockerfile` builds from this directory. 2026-12-11.

* [x] **Render tests** — every provider mount and the LiveView's upload, URLs and width control are tested through real renders. 2026-12-11.

* [x] **CI** — Elixir 1.20.5 on OTP 27–29 with a lint row and a weekly latest-dependencies job; `fine` capped below 0.2 until EXLA 0.13 builds with it. 2026-12-11.

* [x] **Pre-commit hook and formatting** — `.githooks/pre-commit` from localize, and the code formatted. 2026-12-11.

* [x] **Credo** — added, with its strict findings fixed. 2026-12-11.

* [x] **Block untrusted libvips loaders** — `VIPS_BLOCK_UNTRUSTED=1` in both Dockerfiles and `fly.toml`. 2026-12-11.

* [x] **Precompiled libvips in Docker** — dropped the unused libvips source build; vix's precompiled libvips ships in the release. 2026-12-11.

* [x] **Docker toolchain** — both images build on Elixir 1.20.5 and OTP 29.2. 2026-12-11.

* [x] **Elixir requirement** — `mix.exs` requires `~> 1.20`. 2026-12-11.

* [x] **Remove Jason** — Phoenix uses the standard library `JSON`. 2026-12-11.
