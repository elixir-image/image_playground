defmodule ImagePlaygroundWeb.Router do
  use ImagePlaygroundWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ImagePlaygroundWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  scope "/", ImagePlaygroundWeb do
    pipe_through :browser

    live "/", PlaygroundLive, :index
  end

  # `image_plug` mounts. Each provider is `forward`ed at the
  # outermost path that needs to remain in `path_info`. Phoenix's
  # `forward` strips the matched prefix from `path_info` before
  # invoking the inner plug, so forwarding at e.g. `/cdn-cgi/image`
  # would remove those segments and the Cloudflare URL parser
  # (which matches on `["cdn-cgi", "image" | _]`) would reject
  # every request as `malformed_url`.
  #
  # The host app is the source of truth for the upload directory;
  # `ImagePlayground.Uploads.dir/0` is read at boot and passed to
  # every mount as the source-resolver root.

  # The wrapper resolves `:source_resolver` at request time so the
  # upload directory is honoured from runtime env (`UPLOAD_DIR` in
  # the Docker container) rather than from whatever
  # `ImagePlayground.Uploads.dir/0` returned during `mix compile`.
  # See `ImagePlaygroundWeb.RuntimeImagePlug` for the rationale.
  # Each provider mount is wrapped in `ImagePlaygroundWeb.DiskCache`
  # so repeat slider sweeps over the same URL collapse to a
  # `sendfile(2)` instead of re-running the libvips pipeline.
  forward "/img", ImagePlaygroundWeb.DiskCache,
    inner:
      {ImagePlaygroundWeb.RuntimeImagePlug, provider: {Image.Plug.Provider.Cloudflare, []}}

  forward "/cloudinary", ImagePlaygroundWeb.DiskCache,
    inner:
      {ImagePlaygroundWeb.RuntimeImagePlug, provider: {Image.Plug.Provider.Cloudinary, []}}

  # ImageKit URL form is `<host>/<endpoint>/tr:<opts>/<source>`.
  # The provider's parser doesn't auto-detect the endpoint
  # segment (unlike Cloudinary's `<account>`), so we have to
  # tell it explicitly which prefix to strip after the mount.
  # Must match the `<endpoint>` segment the URL projector emits
  # — currently the placeholder `"demo"` (see
  # `Image.Components.URL.imagekit/2`).
  forward "/imagekit", ImagePlaygroundWeb.DiskCache,
    inner:
      {ImagePlaygroundWeb.RuntimeImagePlug,
       provider: {Image.Plug.Provider.ImageKit, [endpoint: "demo"]}}

  forward "/imgix", ImagePlaygroundWeb.DiskCache,
    inner:
      {ImagePlaygroundWeb.RuntimeImagePlug, provider: {Image.Plug.Provider.Imgix, []}}

  # IIIF Image API 3.0. The default endpoint segment in
  # `Image.Plug.Provider.IIIF` is `iiif/3`; we forward at `/iiif/3`
  # and set `:endpoint` to `""` so the provider doesn't expect a
  # second `iiif/3` segment in the path. (Equivalent: forward at
  # `/` and leave the endpoint at its default — the chosen split
  # keeps the URL the same as the canonical IIIF form.)
  forward "/iiif/3", ImagePlaygroundWeb.DiskCache,
    inner:
      {ImagePlaygroundWeb.RuntimeImagePlug,
       provider: {Image.Plug.Provider.IIIF, [endpoint: ""]}}
end
