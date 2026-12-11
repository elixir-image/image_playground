# Start each run with empty upload and render-cache directories, so a
# cached render from an earlier run never answers a request.
directories = [
  Application.fetch_env!(:image_playground, :upload_dir),
  Keyword.fetch!(Application.fetch_env!(:image_plug, :derivative_cache), :dir)
]

for directory <- directories do
  File.rm_rf!(directory)
  File.mkdir_p!(directory)
end

ExUnit.start()
