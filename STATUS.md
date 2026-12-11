# Status

**Status:** application, 2026-12-11

**Blocked on:** image_vision ~> 0.5
**Blocked on:** image_plug 0.4.1

`image_playground` is a Phoenix LiveView app that exercises `image`, `image_plug`, `image_components` and `image_vision` end to end, deployed to fly.io. It is never published to hex. The move to Image 1.0 waits on an `image_vision` release that allows `image ~> 1.0`, and replacing `ImagePlaygroundWeb.DiskCache` with image_plug's derivative cache waits on image_plug 0.4.1, whose ETag includes the rendering libraries' versions. `TODO.md` tracks the work.
