defmodule ImagePlayground.UploadsTest do
  use ExUnit.Case, async: false

  alias ImagePlayground.Uploads

  # Each test gets its own upload directory under the test scratch
  # directory, and the configured one is restored afterwards.
  setup do
    original = Application.fetch_env!(:image_playground, :upload_dir)

    scratch =
      Path.join(Path.dirname(original), "uploads_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(scratch)

    on_exit(fn ->
      Application.put_env(:image_playground, :upload_dir, original)
      File.chmod(scratch, 0o755)
      File.rm_rf!(scratch)
    end)

    %{scratch: scratch}
  end

  describe "dir/0" do
    test "returns the configured directory without creating it", %{scratch: scratch} do
      upload_dir = use_upload_dir(Path.join(scratch, "uploads"))

      assert Uploads.dir() == upload_dir
      refute File.exists?(upload_dir)
    end
  end

  describe "store/2" do
    test "creates the directory, stores by content address and deduplicates", %{scratch: scratch} do
      upload_dir = use_upload_dir(Path.join(scratch, "uploads"))

      assert {:ok, stored} = Uploads.store("bytes", "Photo.JPG")
      assert stored.filename == sha256("bytes") <> ".jpg"
      assert stored.path == Path.join(upload_dir, stored.filename)
      assert stored.size == 5
      assert File.read!(stored.path) == "bytes"

      assert {:ok, ^stored} = Uploads.store("bytes", "copy.jpg")
      assert File.ls!(upload_dir) == [stored.filename]
    end

    test "returns an error when the directory cannot be created", %{scratch: scratch} do
      blocker = Path.join(scratch, "blocker")
      File.write!(blocker, "")
      use_upload_dir(Path.join(blocker, "uploads"))

      assert {:error, %File.Error{action: "create upload directory", reason: :enotdir}} =
               Uploads.store("bytes", "photo.jpg")
    end

    test "returns an error and leaves no file behind when the write fails", %{scratch: scratch} do
      upload_dir = use_upload_dir(Path.join(scratch, "uploads"))
      File.mkdir_p!(upload_dir)
      File.chmod!(upload_dir, 0o555)

      assert {:error, %File.Error{action: "write upload to", reason: :eacces}} =
               Uploads.store("bytes", "photo.jpg")

      assert Enum.empty?(File.ls!(upload_dir))
    end
  end

  describe "store_path/2" do
    test "stores the file's bytes", %{scratch: scratch} do
      use_upload_dir(Path.join(scratch, "uploads"))
      source = Path.join(scratch, "source.png")
      File.write!(source, "png bytes")

      assert {:ok, %{filename: filename}} = Uploads.store_path(source, "source.png")
      assert filename == sha256("png bytes") <> ".png"
    end

    test "returns an error when the source cannot be read", %{scratch: scratch} do
      use_upload_dir(Path.join(scratch, "uploads"))
      missing = Path.join(scratch, "missing.png")

      assert {:error, %File.Error{action: "read upload", reason: :enoent, path: ^missing}} =
               Uploads.store_path(missing, "missing.png")
    end
  end

  describe "cleanup/1" do
    test "removes only uploads older than the maximum age", %{scratch: scratch} do
      upload_dir = use_upload_dir(Path.join(scratch, "uploads"))
      {:ok, fresh} = Uploads.store("fresh", "fresh.jpg")
      {:ok, stale} = Uploads.store("stale", "stale.jpg")
      File.touch!(stale.path, System.os_time(:second) - 7_200)

      assert {:ok, 1} = Uploads.cleanup(3_600)
      assert File.ls!(upload_dir) == [fresh.filename]
    end

    test "returns {:ok, 0} when the directory does not exist yet", %{scratch: scratch} do
      use_upload_dir(Path.join(scratch, "uploads"))

      assert {:ok, 0} = Uploads.cleanup(0)
    end

    test "returns an error when the directory cannot be listed", %{scratch: scratch} do
      blocker = Path.join(scratch, "blocker")
      File.write!(blocker, "")
      use_upload_dir(blocker)

      assert {:error, %File.Error{action: "list upload directory", reason: :enotdir}} =
               Uploads.cleanup(0)
    end
  end

  defp use_upload_dir(path) do
    Application.put_env(:image_playground, :upload_dir, path)
    path
  end

  defp sha256(bytes) do
    :sha256
    |> :crypto.hash(bytes)
    |> Base.encode16(case: :lower)
  end
end
