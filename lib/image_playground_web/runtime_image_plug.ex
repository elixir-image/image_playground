defmodule ImagePlaygroundWeb.RuntimeImagePlug do
  @moduledoc """
  Thin wrapper around `Image.Plug` that resolves `:source_resolver`
  at request time instead of router-compile time.

  ## Why this exists

  `Phoenix.Router.forward/3` evaluates the inner plug's options
  expression at compile time. Writing this directly in the router:

      forward "/img", Image.Plug,
        source_resolver:
          {Image.Plug.SourceResolver.File,
           root: ImagePlayground.Uploads.dir()}

  bakes whatever `Uploads.dir/0` returned during `mix compile` into
  the BEAM file — for the Docker build that's the builder stage's
  `_build/prod/lib/image_playground/priv/uploads` path, which the
  runtime container does not have. The mounted volume at
  `/app/priv/uploads` is then ignored.

  This wrapper takes the provider as `:provider`, looks up the
  upload directory from `Application.get_env/3` on every request,
  and forwards to `Image.Plug` with the freshly-built source
  resolver.

  ## Derivative cache

  Every mount caches its renders with
  `Image.Plug.DerivativeCache.File`, so a repeat slider sweep over the
  same URL is served from disk instead of re-running the libvips
  pipeline. The directory and size limit come from
  `config :image_plug, :derivative_cache`, which also starts
  image_plug's janitor to evict the least recently used entries.

  ## Usage

      forward "/img", ImagePlaygroundWeb.RuntimeImagePlug,
        provider: {Image.Plug.Provider.Cloudflare, []}

  """

  @behaviour Plug

  @impl Plug
  def init(options) do
    options
  end

  @impl Plug
  def call(conn, options) do
    full_options =
      options
      |> Keyword.put(
        :source_resolver,
        {Image.Plug.SourceResolver.File, root: ImagePlayground.Uploads.dir()}
      )
      |> Keyword.put_new(:derivative_cache, Image.Plug.DerivativeCache.File)

    Image.Plug.call(conn, Image.Plug.init(full_options))
  end
end
