import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :image_playground, ImagePlaygroundWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "gqk/Und/AXxGb8UQYBZFhfCGlzYdnLmjnSEl6ZOPrwG3SNlaOfa06YzA/gbjyUxm",
  server: false

# Uploads and cached renders go to a scratch directory that
# `test/test_helper.exs` empties at the start of each run, never to
# `priv/uploads` or the production cache path `/data/derivatives`.
test_tmp_dir = Path.join(System.tmp_dir!(), "image_playground_test")

config :image_playground, upload_dir: Path.join(test_tmp_dir, "uploads")

config :image_plug, :derivative_cache, dir: Path.join(test_tmp_dir, "derivatives")

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
