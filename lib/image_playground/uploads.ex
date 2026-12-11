defmodule ImagePlayground.Uploads do
  @moduledoc """
  Disk storage for user-uploaded images.

  Files are content-addressed: the on-disk filename is the SHA-256 of
  the bytes plus the original extension (`<sha>.jpg`). That gives us:

  * dedupe (re-uploading the same image returns the same handle)
  * collision-free naming without a database
  * cache-friendly URLs (the same content always hits the same path)

  In dev the upload directory is `priv/uploads`. In production the
  Docker image points it at a mounted volume; configure via the
  `:upload_dir` application key (see `config/runtime.exs`).
  """

  @typedoc "A stored upload: its content-addressed filename, path and size in bytes."
  @type stored :: %{filename: String.t(), path: String.t(), size: non_neg_integer()}

  @doc """
  Returns the absolute path to the directory that holds uploaded
  source images.

  The directory is not created here: `store/2` creates it when it
  writes the first upload, so reading the path (as `Plug.Static` and
  the `image_plug` source resolvers do on every request) never touches
  the disk.

  ### Returns

  * the configured `:upload_dir`, or `priv/uploads` when none is set.

  """
  @spec dir() :: String.t()
  def dir do
    Application.get_env(
      :image_playground,
      :upload_dir,
      Path.join(:code.priv_dir(:image_playground), "uploads")
    )
  end

  @doc """
  Stores a binary as a content-addressed upload.

  The bytes are written to a temporary file in the upload directory
  and renamed into place, so a failed write (a full disk, say) never
  leaves a truncated file under the content address for later uploads
  of the same image to be deduplicated against.

  ### Arguments

  * `bytes` is the image data.

  * `original_filename` is the client's filename; only its extension
    is kept.

  ### Returns

  * `{:ok, %{filename: filename, path: path, size: size}}`, or

  * `{:error, %File.Error{}}` when the upload directory cannot be
    created or the file cannot be written.

  """
  @spec store(binary(), String.t()) :: {:ok, stored()} | {:error, File.Error.t()}
  def store(bytes, original_filename) when is_binary(bytes) do
    extension =
      original_filename
      |> Path.extname()
      |> String.downcase()

    sha =
      :sha256
      |> :crypto.hash(bytes)
      |> Base.encode16(case: :lower)

    upload_dir = dir()
    filename = "#{sha}#{extension}"
    path = Path.join(upload_dir, filename)

    with :ok <- make_dir(upload_dir),
         :ok <- write_new(path, bytes) do
      {:ok, %{filename: filename, path: path, size: byte_size(bytes)}}
    end
  end

  @doc """
  Copies an already-on-disk file (such as an `allow_upload` temporary
  path) into the upload directory, content-addressing it.

  ### Arguments

  * `source_path` is the path of the file to copy.

  * `original_filename` is the client's filename; only its extension
    is kept.

  ### Returns

  * `{:ok, %{filename: filename, path: path, size: size}}`, or

  * `{:error, %File.Error{}}` when the source cannot be read or the
    upload cannot be stored.

  """
  @spec store_path(String.t(), String.t()) :: {:ok, stored()} | {:error, File.Error.t()}
  def store_path(source_path, original_filename) do
    case File.read(source_path) do
      {:ok, bytes} ->
        store(bytes, original_filename)

      {:error, reason} ->
        {:error, %File.Error{reason: reason, action: "read upload", path: source_path}}
    end
  end

  @doc """
  Removes uploads older than `max_age_seconds`. Intended to be
  called from a periodic job; safe to call manually.

  ### Arguments

  * `max_age_seconds` is the age, from the file's modification time,
    beyond which an upload is removed. The default is one day.

  ### Returns

  * `{:ok, removed_count}`, which is `{:ok, 0}` when the upload
    directory does not exist yet, or

  * `{:error, %File.Error{}}` when the directory cannot be listed.

  """
  @spec cleanup(non_neg_integer()) :: {:ok, non_neg_integer()} | {:error, File.Error.t()}
  def cleanup(max_age_seconds \\ 86_400) do
    cutoff = System.system_time(:second) - max_age_seconds
    upload_dir = dir()

    case File.ls(upload_dir) do
      {:ok, names} ->
        {:ok, Enum.count(names, &remove_if_stale(Path.join(upload_dir, &1), cutoff))}

      {:error, :enoent} ->
        {:ok, 0}

      {:error, reason} ->
        {:error, %File.Error{reason: reason, action: "list upload directory", path: upload_dir}}
    end
  end

  defp remove_if_stale(path, cutoff) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} when mtime < cutoff ->
        File.rm(path) == :ok

      _other ->
        false
    end
  end

  defp make_dir(upload_dir) do
    case File.mkdir_p(upload_dir) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, %File.Error{reason: reason, action: "create upload directory", path: upload_dir}}
    end
  end

  # An upload already stored under its content address is the same
  # bytes, so it is kept. A new one is written beside it under a
  # unique temporary name and renamed into place, which is atomic on
  # one filesystem; the temporary file is removed if either step fails.
  defp write_new(path, bytes) do
    if File.regular?(path) do
      :ok
    else
      temporary_path = "#{path}.#{System.unique_integer([:positive])}.tmp"

      with :ok <- write_file(temporary_path, bytes) do
        rename_file(temporary_path, path)
      end
    end
  end

  defp write_file(path, bytes) do
    case File.write(path, bytes) do
      :ok ->
        :ok

      {:error, reason} ->
        _ = File.rm(path)
        {:error, %File.Error{reason: reason, action: "write upload to", path: path}}
    end
  end

  defp rename_file(source, destination) do
    case File.rename(source, destination) do
      :ok ->
        :ok

      {:error, reason} ->
        _ = File.rm(source)
        {:error, %File.Error{reason: reason, action: "rename upload to", path: destination}}
    end
  end
end
