defmodule ImagePlaygroundWeb.RuntimeImagePlugTest do
  # Renders an upload through each provider mount in the router, the
  # path every URL the playground emits takes: `RuntimeImagePlug` →
  # `Image.Plug` (with its derivative cache) → `image` (libvips).
  use ImagePlaygroundWeb.ConnCase, async: false

  alias Image.Components.URL
  alias Image.Plug.Pipeline
  alias Image.Plug.Pipeline.Operations
  alias ImagePlayground.Uploads

  @providers [
    cloudflare: "/img",
    cloudinary: "/cloudinary",
    imgix: "/imgix",
    imagekit: "/imagekit",
    iiif: ""
  ]

  setup do
    {:ok, source} = Image.new(800, 600, color: :steelblue)
    {:ok, bytes} = Image.write(source, :memory, suffix: ".jpg")
    {:ok, stored} = Uploads.store(bytes, "runtime_image_plug_test.jpg")

    pipeline = %Pipeline{
      operations: [%Operations.Resize{width: 200, fit: :contain}],
      output: %Operations.Format{type: :webp, quality: 80}
    }

    %{source_path: "/" <> stored.filename, pipeline: pipeline}
  end

  for {provider, host} <- @providers do
    test "#{provider} mount renders an upload", %{conn: conn} = context do
      url =
        URL.unquote(provider)(context.pipeline,
          source_path: context.source_path,
          host: unquote(host)
        )

      # Cloudflare serves WebP only to a request that accepts it, as a
      # browser's image request does.
      conn =
        conn
        |> put_req_header("accept", "image/webp,image/*")
        |> get(url)

      assert conn.status == 200, "GET #{url} returned #{conn.status}: #{inspect(conn.resp_body)}"
      assert ["image/webp" <> _] = get_resp_header(conn, "content-type")

      assert {:ok, image} = Image.from_binary(conn.resp_body)
      assert Image.width(image) == 200
      assert Image.height(image) == 150
    end
  end

  # Outside prod, image_plug's `:on_error` policy answers a failed
  # request with a placeholder PNG naming the error, not a render.
  @tag :capture_log
  test "a missing upload gets the error placeholder, which is not cached", %{
    conn: conn,
    pipeline: pipeline
  } do
    url = URL.cloudflare(pipeline, source_path: "/no_such_upload.jpg", host: "/img")
    conn = get(conn, url)

    assert get_resp_header(conn, "x-image-plug-error") == ["source_not_found"]
    assert ["image/png" <> _] = get_resp_header(conn, "content-type")

    # Drawn without libvips' SVG loader, which the playground blocks.
    assert {:ok, placeholder} = Image.from_binary(conn.resp_body)
    assert {Image.width(placeholder), Image.height(placeholder)} == {400, 300}

    repeat = get(build_conn(), url)

    refute get_resp_header(repeat, "x-image-plug-cache") == ["hit"]
    assert get_resp_header(repeat, "x-image-plug-error") == ["source_not_found"]
  end

  test "a repeat request is served from the derivative cache",
       %{pipeline: %Pipeline{} = pipeline} = context do
    # A pipeline no other test renders, so the first request misses.
    pipeline = %{pipeline | operations: [%Operations.Resize{width: 120, fit: :contain}]}
    url = URL.cloudflare(pipeline, source_path: context.source_path, host: "/img")

    first = get(build_conn(), url)
    assert get_resp_header(first, "x-image-plug-cache") == ["miss"]

    repeat = repeat_until_cached(url)
    assert get_resp_header(repeat, "x-image-plug-cache") == ["hit"]
    assert repeat.status == 200
    assert repeat.resp_body == first.resp_body
  end

  # image_plug stores a render after it has sent the response, so a
  # repeat that follows at once can arrive before the entry is written.
  defp repeat_until_cached(url, attempts \\ 50) do
    conn = get(build_conn(), url)

    if get_resp_header(conn, "x-image-plug-cache") == ["hit"] or attempts == 1 do
      conn
    else
      Process.sleep(20)
      repeat_until_cached(url, attempts - 1)
    end
  end
end
