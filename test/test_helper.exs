# Start each run with empty upload and render-cache directories, so a
# cached render from an earlier run never answers a request.
for key <- [:upload_dir, :disk_cache_dir] do
  directory = Application.fetch_env!(:image_playground, key)
  File.rm_rf!(directory)
  File.mkdir_p!(directory)
end

ExUnit.start()
