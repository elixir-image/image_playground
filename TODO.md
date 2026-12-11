# TODO

Work on the playground: the move to Image 1.0, then the cleanup the 2026-12-11 review found. The review is in the session notes, not in this repository; the items below carry what matters.

## Open

* [ ] **Move to Image 1.0** — `image ~> 1.0`, `color ~> 1.2`, `image_plug ~> 0.4`, `image_components ~> 0.3`, `image_vision ~> 0.5`; remove `scholar`. `image_vision` 0.5.0 is on hex, so nothing blocks it. Then `nx_image` 0.2 and `lazy_html` 0.1.16 once Nx 1.0 and fine 0.2 are allowed.

* [ ] **Silence the OTP 29 SCTP notice** — the release prints "Failed open sctp dynamic library: libsctp.so.1" at start; add `libsctp1` to both Dockerfiles' runtime packages.

## Blocked

* [ ] **Replace `DiskCache` with image_plug's derivative cache** — `Image.Plug.DerivativeCache.File` on `/data/cache` with `:max_bytes` sized for the shared 3 GB volume; it evicts, and never stores error or fallback responses, which `DiskCache` does today (its `cacheable?/1` checks only for status 200). Blocked on image_plug 0.4.1, whose ETag includes the library versions, so renders made before an upgrade are not served after it.

## Deferred

* [ ] **Block untrusted libvips loaders in local development** — the Docker images and fly.io set `VIPS_BLOCK_UNTRUSTED`; `mix phx.server` does not. Calling `Vix.Vips.block_untrusted_set(true)` in `ImagePlayground.Application.start/2` would cover every environment.

## Done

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
