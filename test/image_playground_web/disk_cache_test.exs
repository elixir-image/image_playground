defmodule ImagePlaygroundWeb.DiskCacheTest do
  use ExUnit.Case, async: true

  import Plug.Test

  alias ImagePlaygroundWeb.DiskCache

  defmodule EchoBuffered do
    @behaviour Plug

    def init(opts), do: opts

    def call(conn, opts) do
      body = Keyword.get(opts, :body, "hello")
      content_type = Keyword.get(opts, :content_type, "text/plain")

      conn
      |> Plug.Conn.put_resp_header("content-type", content_type)
      |> Plug.Conn.send_resp(200, body)
    end
  end

  defmodule EchoChunked do
    @behaviour Plug

    def init(opts), do: opts

    def call(conn, opts) do
      chunks = Keyword.get(opts, :chunks, ["hel", "lo ", "world"])
      content_type = Keyword.get(opts, :content_type, "application/octet-stream")

      conn =
        conn
        |> Plug.Conn.put_resp_header("content-type", content_type)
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
      opts =
        DiskCache.init(
          inner: {EchoBuffered, body: "first response", content_type: "text/plain"},
          cache_dir: cache_dir
        )

      conn1 = conn(:get, "/things/abc") |> DiskCache.call(opts)

      assert conn1.status == 200
      assert conn1.resp_body == "first response"
      assert Plug.Conn.get_resp_header(conn1, "x-disk-cache") == ["miss"]

      # Wait for the async write — actually it's synchronous in our impl
      # but the test below confirms via the read.

      opts2 =
        DiskCache.init(
          inner: {EchoBuffered, body: "should not see this", content_type: "text/plain"},
          cache_dir: cache_dir
        )

      conn2 = conn(:get, "/things/abc") |> DiskCache.call(opts2)

      assert conn2.status == 200
      assert Plug.Conn.get_resp_header(conn2, "x-disk-cache") == ["hit"]
      # send_file leaves resp_body as nil but the file path is set on the adapter.
      # We can read the file off disk to confirm content.
    end

    test "different URLs produce independent cache entries", %{cache_dir: cache_dir} do
      opts_a = DiskCache.init(inner: {EchoBuffered, body: "A"}, cache_dir: cache_dir)
      opts_b = DiskCache.init(inner: {EchoBuffered, body: "B"}, cache_dir: cache_dir)

      conn(:get, "/a") |> DiskCache.call(opts_a)
      conn(:get, "/b") |> DiskCache.call(opts_b)

      cached_files =
        cache_dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".bin"))

      assert length(cached_files) == 2
    end
  end

  describe "chunked responses" do
    test "miss captures every chunk, hit serves concatenated body", %{cache_dir: cache_dir} do
      opts =
        DiskCache.init(
          inner: {EchoChunked, chunks: ["one ", "two ", "three"]},
          cache_dir: cache_dir
        )

      conn(:get, "/chunked") |> DiskCache.call(opts)

      [body_file] =
        cache_dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".bin"))

      assert File.read!(Path.join(cache_dir, body_file)) == "one two three"
    end
  end

  describe "non-cacheable responses" do
    test "404 from inner plug doesn't write to disk", %{cache_dir: cache_dir} do
      defmodule NotFound do
        @behaviour Plug
        def init(opts), do: opts

        def call(conn, _opts) do
          Plug.Conn.send_resp(conn, 404, "nope")
        end
      end

      opts = DiskCache.init(inner: NotFound, cache_dir: cache_dir)
      conn(:get, "/missing") |> DiskCache.call(opts)

      assert File.ls!(cache_dir) == []
    end
  end

  describe "enabled? flag" do
    test "false bypasses the cache entirely", %{cache_dir: cache_dir} do
      opts =
        DiskCache.init(
          inner: {EchoBuffered, body: "x"},
          cache_dir: cache_dir,
          enabled?: false
        )

      conn = conn(:get, "/x") |> DiskCache.call(opts)

      assert conn.status == 200
      assert Plug.Conn.get_resp_header(conn, "x-disk-cache") == []
      assert File.ls!(cache_dir) == []
    end
  end

  describe "cache key" do
    test "Accept header is part of the key (format=auto varies on it)", %{cache_dir: cache_dir} do
      opts = DiskCache.init(inner: {EchoBuffered, body: "x"}, cache_dir: cache_dir)

      conn(:get, "/img")
      |> Plug.Conn.put_req_header("accept", "image/avif")
      |> DiskCache.call(opts)

      conn(:get, "/img")
      |> Plug.Conn.put_req_header("accept", "image/webp")
      |> DiskCache.call(opts)

      bin_count =
        cache_dir |> File.ls!() |> Enum.count(&String.ends_with?(&1, ".bin"))

      assert bin_count == 2
    end
  end
end
