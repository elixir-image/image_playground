import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/image_playground start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :image_playground, ImagePlaygroundWeb.Endpoint, server: true
end

config :image_playground, ImagePlaygroundWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# When UPLOAD_DIR is set (typical in Docker), pin the upload
# directory to that absolute path so the volume mount and the
# release's source resolver agree. Without this, the release
# would default to its own priv/uploads inside the BEAM tree
# (`/app/lib/image_playground-<vsn>/priv/uploads`) which the
# Dockerfile's VOLUME doesn't reach.
if upload_dir = System.get_env("UPLOAD_DIR") do
  config :image_playground, :upload_dir, upload_dir
end

# When IMAGE_VISION_CACHE_DIR is set (typical in Docker / fly.io),
# tell `image_vision`'s ModelCache to use that absolute path for
# downloaded ONNX / Bumblebee weights. Lets a mounted volume
# survive container restarts so face detection's YuNet model is
# downloaded once, not on every cold start.
if cache_dir = System.get_env("IMAGE_VISION_CACHE_DIR") do
  config :image_vision, :cache_dir, cache_dir
end

# IMAGE_CACHE_DIR and IMAGE_CACHE_MAX_BYTES override where image_plug
# caches rendered derivatives and the size its janitor keeps them
# under.
if derivative_dir = System.get_env("IMAGE_CACHE_DIR") do
  config :image_plug, :derivative_cache, dir: derivative_dir
end

if max_bytes = System.get_env("IMAGE_CACHE_MAX_BYTES") do
  config :image_plug, :derivative_cache, max_bytes: String.to_integer(max_bytes)
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  # URL_PORT / URL_SCHEME let self-hosted deployments expose over
  # plain HTTP (defaults match the in-container HTTP port). Set
  # `URL_PORT=443 URL_SCHEME=https` when sitting behind a TLS
  # terminator.
  url_port = String.to_integer(System.get_env("URL_PORT", "4000"))
  url_scheme = System.get_env("URL_SCHEME", "http")

  config :image_playground, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :image_playground, ImagePlaygroundWeb.Endpoint,
    url: [host: host, port: url_port, scheme: url_scheme],
    http: [
      # Bind on all IPv4 interfaces so fly-proxy's `0.0.0.0:4000`
      # health check reaches us. BEAM's IPv6 sockets default to
      # IPV6_V6ONLY=1, so `{0, 0, 0, 0, 0, 0, 0, 0}` does NOT
      # accept IPv4 connections and fly's IPv4 probe fails with
      # "not listening on the expected address" even though the
      # machine boots cleanly.
      ip: {0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :image_playground, ImagePlaygroundWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :image_playground, ImagePlaygroundWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
