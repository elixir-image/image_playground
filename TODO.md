# TODO

Work on the playground: the move to Image 1.0, then the cleanup the 2026-12-11 review found. The review is in the session notes, not in this repository; the items below carry what matters.

## Open

* [ ] **Refresh the README** — the quick start still says OTP 27 / Elixir 1.18 and `brew install vips`, and refers to an `image_dep_with_path/2` sibling override that does not exist (as do the `mix.exs` comment and the full `Dockerfile`, which copies sibling checkouts it never uses). Also "honest", `sh` fences, `-` bullets, no `## License` or `LICENSE.md`.

* [ ] **Stop a crafted tint from crashing the LiveView** — `hex_to_rgb/1` in `playground_live.ex` calls `String.to_integer(r, 16)`, which raises for `#zzzzzz`; use `Integer.parse(r, 16)`.

* [ ] **Return errors from `Uploads.store_path/2`** — it uses `File.read!`/`File.write!` and its caller matches `{:ok, _} =`, so a disk failure crashes the upload.

* [ ] **Bring the code to the house style** — keyword-form `def ..., do:` throughout `playground_live.ex`, `opts` in `application.ex`, `rescue` as control flow in `disk_cache.ex`, single-line pipelines.

* [ ] **Update the remaining outdated dependencies** — phoenix 1.8.18, bandit 1.15, req 0.7, nx_image 0.2, tailwind 0.5; phoenix_live_view 1.2 needs the `~> 1.1.0` requirement widened.

* [ ] **Silence the OTP 29 SCTP notice** — the release prints "Failed open sctp dynamic library: libsctp.so.1" at start; add `libsctp1` to both Dockerfiles' runtime packages.

## Blocked

* [ ] **Move to Image 1.0** — `image ~> 1.0`, `color ~> 1.2`, `image_plug ~> 0.4`, `image_components ~> 0.3`, `image_vision ~> 0.5`; remove `scholar`. Blocked on `image_vision` 0.5, the last sibling still requiring `image ~> 0.66`.

* [ ] **Replace `DiskCache` with image_plug's derivative cache** — `Image.Plug.DerivativeCache.File` on `/data/cache` with `:max_bytes` sized for the shared 3 GB volume; it evicts, and never stores error or fallback responses, which `DiskCache` does today (its `cacheable?/1` checks only for status 200). Blocked on image_plug 0.4.1, whose ETag includes the library versions, so renders made before an upgrade are not served after it.

## Deferred

* [ ] **Block untrusted libvips loaders in local development** — the Docker images and fly.io set `VIPS_BLOCK_UNTRUSTED`; `mix phx.server` does not. Calling `Vix.Vips.block_untrusted_set(true)` in `ImagePlayground.Application.start/2` would cover every environment.

## Done

* [x] **Render tests** — every provider mount and the LiveView's upload, URLs and width control are tested through real renders. 2026-12-11.

* [x] **CI** — Elixir 1.20.5 on OTP 27–29 with a lint row and a weekly latest-dependencies job; `fine` capped below 0.2 until EXLA 0.13 builds with it. 2026-12-11.

* [x] **Pre-commit hook and formatting** — `.githooks/pre-commit` from localize, and the code formatted. 2026-12-11.

* [x] **Credo** — added, with its strict findings fixed. 2026-12-11.

* [x] **Block untrusted libvips loaders** — `VIPS_BLOCK_UNTRUSTED=1` in both Dockerfiles and `fly.toml`. 2026-12-11.

* [x] **Precompiled libvips in Docker** — dropped the unused libvips source build; vix's precompiled libvips ships in the release. 2026-12-11.

* [x] **Docker toolchain** — both images build on Elixir 1.20.5 and OTP 29.2. 2026-12-11.

* [x] **Elixir requirement** — `mix.exs` requires `~> 1.20`. 2026-12-11.

* [x] **Remove Jason** — Phoenix uses the standard library `JSON`. 2026-12-11.
