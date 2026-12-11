defmodule ImagePlaygroundWeb.DiskCache do
  @moduledoc """
  On-disk response cache for `Image.Plug` mounts.

  Wraps an inner plug. On request entry the URL is hashed into
  a cache key; if a cached body exists on disk it's served via
  `Plug.Conn.send_file/3` and the inner plug is skipped. On
  cache miss the inner plug is run against an in-process
  `Plug.Test` conn so the response bytes can be captured —
  Bandit's `Bandit.Adapter` reaches into the payload struct
  directly during response commit and rejects any wrapping
  adapter, so we use the test adapter for capture and forward
  the captured body to the real conn via `Plug.Conn.send_resp/3`.

  ## Why this exists

  `image_plug` transforms take seconds on a `shared-cpu-2x`
  fly.io machine — long enough that a slider sweep in the
  playground UI can fill the per-machine concurrency limit
  before transforms drain. Serving repeat URLs from disk
  collapses the second-sweep cost to a `sendfile(2)` syscall.

  ## Cache key

  SHA-256 over `method | request_path | query_string | accept`.
  `accept` is included because `format=auto` responses vary on
  it; the URL alone isn't sufficient.

  ## What is cached

  Only a finished `200` with a body. A response image_plug marks with
  `x-image-plug-error` is never cached: that is its error placeholder
  outside prod, or the original source served in place of a failed
  render in prod, and caching it would serve the failure for good.
  Nor is a response whose `cache-control` says `no-store` or
  `private`.

  ## Layout

  Entries live in a `v2/` subdirectory of `:cache_dir`. Entries from
  before it, in `:cache_dir` itself, may hold cached error responses,
  so they are never read, and can be deleted.

  ## Eviction

  None. The cache directory grows until you delete it. For the
  playground's 3 GB volume and per-response sizes in the
  100 KB–1 MB range, that's tens of thousands of entries
  before space matters.

  ## Streaming vs buffering

  On cache miss the response is buffered in memory (the
  full body lands in `resp_body` of the test conn before
  being sent). For image transforms in the 100 KB–1 MB range
  that's fine. The cost is paid once per unique URL; every
  subsequent request is a `send_file` and never touches the
  pipeline.

  ## Configuration

  Pass options at plug init time:

  * `:inner` is the wrapped plug as `{module, options}` or
    a bare module atom.

  * `:cache_dir` is the root directory for cache files.
    Defaults to `Application.get_env(:image_playground,
    :disk_cache_dir, "/data/cache")`.

  * `:enabled?` toggles the cache at request time. Defaults to
    `true`. Useful for disabling under a test environment flag.
  """

  @behaviour Plug

  alias Plug.Conn

  require Logger

  # Request headers that are forwarded into the captured
  # in-process plug call. Accept is critical for `format=auto`;
  # cookie / authorization may matter for signed-URL providers.
  @forwarded_req_headers ~w(accept accept-encoding accept-language cookie authorization)

  # Entries are kept under this subdirectory of the cache directory.
  # Entries written before it may hold cached error responses, so they
  # are left unread.
  @layout_version "v2"

  # Response headers that are forwarded from the captured conn
  # back to the real client. Anything Bandit owns (date, server,
  # transfer-encoding, content-length) is omitted — Bandit will
  # set those itself when we send_resp.
  @owned_resp_headers ~w(content-type cache-control etag vary
                         x-image-plug-format-fallback x-image-plug-error
                         last-modified)

  @impl Plug
  def init(options) do
    inner =
      case Keyword.fetch!(options, :inner) do
        {module, inner_options} -> {module, module.init(inner_options)}
        module when is_atom(module) -> {module, module.init([])}
      end

    %{
      inner: inner,
      cache_dir:
        Keyword.get_lazy(options, :cache_dir, fn ->
          Application.get_env(:image_playground, :disk_cache_dir, "/data/cache")
        end),
      enabled?: Keyword.get(options, :enabled?, true)
    }
  end

  @impl Plug
  def call(conn, %{enabled?: false, inner: {inner_module, inner_state}}) do
    inner_module.call(conn, inner_state)
  end

  def call(conn, %{inner: inner, cache_dir: cache_dir}) do
    key = cache_key(conn)
    body_path = Path.join([cache_dir, @layout_version, key <> ".bin"])
    meta_path = Path.join([cache_dir, @layout_version, key <> ".meta"])

    case File.read(meta_path) do
      {:ok, meta} ->
        serve_from_cache(conn, body_path, meta)

      {:error, _} ->
        render_and_cache(conn, inner, body_path, meta_path)
    end
  end

  # ---- cache hit ----

  defp serve_from_cache(conn, body_path, meta) do
    {content_type, cache_control} = decode_meta(meta)

    conn
    |> put_header_if_present("content-type", content_type)
    |> put_header_if_present("cache-control", cache_control)
    |> Conn.put_resp_header("x-disk-cache", "hit")
    |> Conn.send_file(200, body_path)
    |> Conn.halt()
  end

  defp put_header_if_present(conn, _key, nil) do
    conn
  end

  defp put_header_if_present(conn, _key, "") do
    conn
  end

  defp put_header_if_present(conn, key, value) do
    Conn.put_resp_header(conn, key, value)
  end

  # ---- cache miss ----

  defp render_and_cache(conn, {inner_module, inner_state}, body_path, meta_path) do
    test_conn = build_capture_conn(conn)
    captured = inner_module.call(test_conn, inner_state)

    if cacheable?(captured) do
      write_to_disk(captured, body_path, meta_path)
    end

    conn
    |> copy_resp_headers(captured)
    |> Conn.put_resp_header("x-disk-cache", "miss")
    |> Conn.send_resp(captured.status || 500, captured.resp_body || "")
  end

  defp build_capture_conn(conn) do
    path = "/" <> Enum.join(conn.path_info, "/")

    target =
      if conn.query_string in [nil, ""] do
        path
      else
        path <> "?" <> conn.query_string
      end

    base = Plug.Test.conn(conn.method, target)

    # Preserve the prefix the router stripped before forwarding
    # so the inner provider sees the same script_name it would
    # have via the live router.
    base = %{base | script_name: conn.script_name}

    Enum.reduce(@forwarded_req_headers, base, fn header, acc ->
      case Conn.get_req_header(conn, header) do
        [] -> acc
        [value | _] -> Conn.put_req_header(acc, header, value)
      end
    end)
  end

  defp copy_resp_headers(conn, captured) do
    Enum.reduce(@owned_resp_headers, conn, fn header, acc ->
      case Conn.get_resp_header(captured, header) do
        [] -> acc
        [value | _] -> Conn.put_resp_header(acc, header, value)
      end
    end)
  end

  # Only successful, finished responses with a body, and never an
  # image_plug error response or one its sender forbids storing.
  defp cacheable?(%Conn{status: 200, state: state, resp_body: body} = conn)
       when state in [:sent, :chunked] and is_binary(body) and body != "" do
    not error_response?(conn) and storable?(conn)
  end

  defp cacheable?(_) do
    false
  end

  defp error_response?(conn) do
    match?([_ | _], Conn.get_resp_header(conn, "x-image-plug-error"))
  end

  defp storable?(conn) do
    directives =
      conn
      |> Conn.get_resp_header("cache-control")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.downcase(String.trim(&1)))

    not Enum.any?(directives, &(&1 in ["no-store", "private"]))
  end

  # A failed write is logged and the response is still served; it is
  # rendered again on the next request. The body goes to a unique
  # temporary file first, so concurrent misses for one key never
  # interleave, and the meta file, which marks an entry as present, is
  # written last.
  defp write_to_disk(captured, body_path, meta_path) do
    temporary_path = "#{body_path}.#{System.unique_integer([:positive])}.tmp"

    result =
      with :ok <- File.mkdir_p(Path.dirname(body_path)),
           :ok <- File.write(temporary_path, captured.resp_body),
           :ok <- File.rename(temporary_path, body_path) do
        File.write(meta_path, encode_meta(captured))
      end

    case result do
      :ok ->
        :ok

      {:error, reason} ->
        _ = File.rm(temporary_path)
        Logger.warning("disk_cache write failed: #{:file.format_error(reason)}")
        :ok
    end
  end

  # ---- meta encoding ----

  defp encode_meta(conn) do
    content_type = first_header(conn, &Conn.get_resp_header/2, "content-type")
    cache_control = first_header(conn, &Conn.get_resp_header/2, "cache-control")
    "content-type: #{content_type}\ncache-control: #{cache_control}\n"
  end

  defp decode_meta(meta) do
    map =
      meta
      |> String.split("\n", trim: true)
      |> Enum.reduce(%{}, fn line, acc ->
        case String.split(line, ": ", parts: 2) do
          [key, value] -> Map.put(acc, key, value)
          _ -> acc
        end
      end)

    {Map.get(map, "content-type"), Map.get(map, "cache-control")}
  end

  # ---- key ----

  defp cache_key(conn) do
    accept = first_header(conn, &Conn.get_req_header/2, "accept")

    raw = [
      conn.method,
      "|",
      conn.request_path,
      "|",
      conn.query_string || "",
      "|",
      accept
    ]

    :sha256
    |> :crypto.hash(raw)
    |> Base.url_encode64(padding: false)
  end

  defp first_header(conn, get_header, name) do
    conn
    |> get_header.(name)
    |> List.first("")
  end
end
