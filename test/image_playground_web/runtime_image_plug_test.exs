defmodule ImagePlaygroundWeb.RuntimeImagePlugTest do
  # Renders an upload through each provider mount in the router, the
  # path every URL the playground emits takes: `DiskCache` →
  # `RuntimeImagePlug` → `Image.Plug` → `image` (libvips).
  use ImagePlaygroundWeb.ConnCase, async: false

  alias Image.Components.URL
  alias Image.Plug.Pipeline
  alias Image.Plug.Pipeline.Ops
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
      ops: [%Ops.Resize{width: 200, fit: :contain}],
      output: %Ops.Format{type: :webp, quality: 80}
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

      conn = get(conn, url)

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

    repeat = get(build_conn(), url)

    assert get_resp_header(repeat, "x-disk-cache") == ["miss"]
    assert get_resp_header(repeat, "x-image-plug-error") == ["source_not_found"]
  end
end
