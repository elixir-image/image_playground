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

  @doc """
  Returns the absolute path to the directory that holds uploaded
  source images. Created on demand if it does not exist.
  """
  @spec dir() :: String.t()
  def dir do
    path =
      Application.get_env(
        :image_playground,
        :upload_dir,
        Path.join(:code.priv_dir(:image_playground), "uploads")
      )

    File.mkdir_p!(path)
    path
  end

  @doc """
  Stores a binary as a content-addressed upload. Returns
  `{:ok, %{filename: name, path: path, size: bytes}}`.
  """
  @spec store(binary, String.t()) ::
          {:ok, %{filename: String.t(), path: String.t(), size: non_neg_integer()}}
  def store(bytes, original_filename) when is_binary(bytes) do
    ext = original_filename |> Path.extname() |> String.downcase()
    sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    filename = "#{sha}#{ext}"
    path = Path.join(dir(), filename)

    unless File.exists?(path) do
      File.write!(path, bytes)
    end

    {:ok, %{filename: filename, path: path, size: byte_size(bytes)}}
  end

  @doc """
  Copies an already-on-disk file (e.g. an `allow_upload` temp path)
  into the upload dir, content-addressing it.
  """
  @spec store_path(String.t(), String.t()) ::
          {:ok, %{filename: String.t(), path: String.t(), size: non_neg_integer()}}
  def store_path(source_path, original_filename) do
    source_path |> File.read!() |> store(original_filename)
  end

  @doc """
  Removes uploads older than `max_age_seconds`. Intended to be
  called from a periodic job; safe to call manually.
  """
  @spec cleanup(non_neg_integer()) :: {:ok, non_neg_integer()}
  def cleanup(max_age_seconds \\ 86_400) do
    cutoff = System.system_time(:second) - max_age_seconds
    upload_dir = dir()

    removed =
      upload_dir
      |> File.ls!()
      |> Enum.reduce(0, fn name, acc ->
        path = Path.join(upload_dir, name)

        case File.stat(path, time: :posix) do
          {:ok, %File.Stat{mtime: mtime}} when mtime < cutoff ->
            _ = File.rm(path)
            acc + 1

          _ ->
            acc
        end
      end)

    {:ok, removed}
  end
end
