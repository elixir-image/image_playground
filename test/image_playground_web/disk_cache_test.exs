defmodule ImagePlaygroundWeb.DiskCacheTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias ImagePlaygroundWeb.DiskCache

  defmodule EchoBuffered do
    @behaviour Plug

    # What image_plug sends with a successful render.
    @cache_control "public, max-age=86400"

    def init(options) do
      options
    end

    def call(conn, options) do
      body = Keyword.get(options, :body, "hello")
      content_type = Keyword.get(options, :content_type, "text/plain")

      conn
      |> Plug.Conn.put_resp_header("content-type", content_type)
      |> Plug.Conn.put_resp_header(
        "cache-control",
        Keyword.get(options, :cache_control, @cache_control)
      )
      |> maybe_put_error(Keyword.get(options, :error))
      |> Plug.Conn.send_resp(200, body)
    end

    defp maybe_put_error(conn, nil) do
      conn
    end

    defp maybe_put_error(conn, tag) do
      Plug.Conn.put_resp_header(conn, "x-image-plug-error", tag)
    end
  end

  defmodule EchoChunked do
    @behaviour Plug

    @cache_control "public, max-age=86400"

    def init(options) do
      options
    end

    def call(conn, options) do
      chunks = Keyword.get(options, :chunks, ["hel", "lo ", "world"])
      content_type = Keyword.get(options, :content_type, "application/octet-stream")

      conn =
        conn
        |> Plug.Conn.put_resp_header("content-type", content_type)
        |> Plug.Conn.put_resp_header("cache-control", @cache_control)
        |> Plug.Conn.send_chunked(200)

      Enum.reduce(chunks, conn, fn chunk, acc ->
        {:ok, acc} = Plug.Conn.chunk(acc, chunk)
        acc
      end)
    end
  end

  setup do
    tmp = Path.join(System.tmp_dir!(), "disk_cache_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    %{cache_dir: tmp}
  end

  describe "buffered responses" do
    test "miss writes to disk, hit serves from disk", %{cache_dir: cache_dir} do
      options =
        DiskCache.init(
          inner: {EchoBuffered, body: "first response", content_type: "text/plain"},
          cache_dir: cache_dir
        )

      first_conn = DiskCache.call(conn(:get, "/things/abc"), options)

      assert first_conn.status == 200
      assert first_conn.resp_body == "first response"
      assert Plug.Conn.get_resp_header(first_conn, "x-disk-cache") == ["miss"]

      # Wait for the async write — actually it's synchronous in our impl
      # but the test below confirms via the read.

      second_options =
        DiskCache.init(
          inner: {EchoBuffered, body: "should not see this", content_type: "text/plain"},
          cache_dir: cache_dir
        )

      second_conn = DiskCache.call(conn(:get, "/things/abc"), second_options)

      assert second_conn.status == 200
      assert Plug.Conn.get_resp_header(second_conn, "x-disk-cache") == ["hit"]
      # send_file leaves resp_body as nil but the file path is set on the adapter.
      # We can read the file off disk to confirm content.
    end

    test "different URLs produce independent cache entries", %{cache_dir: cache_dir} do
      options_a = DiskCache.init(inner: {EchoBuffered, body: "A"}, cache_dir: cache_dir)
      options_b = DiskCache.init(inner: {EchoBuffered, body: "B"}, cache_dir: cache_dir)

      DiskCache.call(conn(:get, "/a"), options_a)
      DiskCache.call(conn(:get, "/b"), options_b)

      cached_files =
        cache_dir
        |> entries_dir()
        |> File.ls!()
        |> Enum.filter(&String.ends_with?(&1, ".bin"))

      assert length(cached_files) == 2
    end
  end

  describe "chunked responses" do
    test "miss captures every chunk, hit serves concatenated body", %{cache_dir: cache_dir} do
      options =
        DiskCache.init(
          inner: {EchoChunked, chunks: ["one ", "two ", "three"]},
          cache_dir: cache_dir
        )

      DiskCache.call(conn(:get, "/chunked"), options)

      [body_file] =
        cache_dir
        |> entries_dir()
        |> File.ls!()
        |> Enum.filter(&String.ends_with?(&1, ".bin"))

      assert File.read!(Path.join(entries_dir(cache_dir), body_file)) == "one two three"
    end
  end

  describe "non-cacheable responses" do
    test "404 from inner plug doesn't write to disk", %{cache_dir: cache_dir} do
      defmodule NotFound do
        @behaviour Plug
        def init(options) do
          options
        end

        def call(conn, _options) do
          Plug.Conn.send_resp(conn, 404, "nope")
        end
      end

      options = DiskCache.init(inner: NotFound, cache_dir: cache_dir)
      DiskCache.call(conn(:get, "/missing"), options)

      assert Enum.empty?(File.ls!(cache_dir))
    end
  end

  describe "failed cache writes" do
    @tag :capture_log
    test "still serve the response and cache nothing", %{cache_dir: cache_dir} do
      blocker = Path.join(cache_dir, "blocker")
      File.write!(blocker, "")

      options =
        DiskCache.init(
          inner: {EchoBuffered, body: "served anyway"},
          cache_dir: Path.join(blocker, "cache")
        )

      {conn, log} =
        ExUnit.CaptureLog.with_log(fn ->
          DiskCache.call(conn(:get, "/write-fails"), options)
        end)

      assert conn.status == 200
      assert conn.resp_body == "served anyway"
      assert Plug.Conn.get_resp_header(conn, "x-disk-cache") == ["miss"]
      assert log =~ "disk_cache write failed: not a directory"
      assert File.ls!(cache_dir) == ["blocker"]
    end
  end

  describe "responses that are not cached" do
    test "an image_plug error response", %{cache_dir: cache_dir} do
      options =
        DiskCache.init(
          inner: {EchoBuffered, body: "the original source", error: "timeout"},
          cache_dir: cache_dir
        )

      first_conn = DiskCache.call(conn(:get, "/failed"), options)
      second_conn = DiskCache.call(conn(:get, "/failed"), options)

      assert first_conn.resp_body == "the original source"
      assert Plug.Conn.get_resp_header(second_conn, "x-disk-cache") == ["miss"]
      assert Enum.empty?(File.ls!(cache_dir))
    end

    for cache_control <- ["no-store", "private, max-age=60", "public, No-Store"] do
      test "a response with cache-control #{cache_control}", %{cache_dir: cache_dir} do
        options =
          DiskCache.init(
            inner: {EchoBuffered, body: "x", cache_control: unquote(cache_control)},
            cache_dir: cache_dir
          )

        DiskCache.call(conn(:get, "/uncached"), options)

        assert Enum.empty?(File.ls!(cache_dir))
      end
    end
  end

  describe "layout" do
    test "entries written before v2 are not read", %{cache_dir: cache_dir} do
      options = DiskCache.init(inner: {EchoBuffered, body: "fresh render"}, cache_dir: cache_dir)
      DiskCache.call(conn(:get, "/layout"), options)
      [meta_file] = Enum.filter(File.ls!(entries_dir(cache_dir)), &String.ends_with?(&1, ".meta"))
      key = Path.rootname(meta_file)

      File.rm_rf!(entries_dir(cache_dir))
      File.write!(Path.join(cache_dir, key <> ".bin"), "a cached error")
      File.write!(Path.join(cache_dir, key <> ".meta"), "content-type: image/png\n")

      conn = DiskCache.call(conn(:get, "/layout"), options)

      assert Plug.Conn.get_resp_header(conn, "x-disk-cache") == ["miss"]
      assert conn.resp_body == "fresh render"
    end
  end

  describe "enabled? flag" do
    test "false bypasses the cache entirely", %{cache_dir: cache_dir} do
      options =
        DiskCache.init(
          inner: {EchoBuffered, body: "x"},
          cache_dir: cache_dir,
          enabled?: false
        )

      conn = DiskCache.call(conn(:get, "/x"), options)

      assert conn.status == 200
      assert Enum.empty?(Plug.Conn.get_resp_header(conn, "x-disk-cache"))
      assert Enum.empty?(File.ls!(cache_dir))
    end
  end

  describe "cache key" do
    test "Accept header is part of the key (format=auto varies on it)", %{cache_dir: cache_dir} do
      options = DiskCache.init(inner: {EchoBuffered, body: "x"}, cache_dir: cache_dir)

      conn(:get, "/img")
      |> Plug.Conn.put_req_header("accept", "image/avif")
      |> DiskCache.call(options)

      conn(:get, "/img")
      |> Plug.Conn.put_req_header("accept", "image/webp")
      |> DiskCache.call(options)

      bin_count =
        cache_dir
        |> entries_dir()
        |> File.ls!()
        |> Enum.count(&String.ends_with?(&1, ".bin"))

      assert bin_count == 2
    end
  end

  defp entries_dir(cache_dir) do
    Path.join(cache_dir, "v2")
  end
end
