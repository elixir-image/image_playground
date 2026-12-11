defmodule ImagePlaygroundWeb.PlaygroundLiveTest do
  use ImagePlaygroundWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @providers ~w(cloudflare cloudinary imgix imagekit iiif)

  @controls ~w(width height dpr fit gravity face_zoom format quality metadata blur sharpen
               brightness contrast saturation gamma vignette tint)

  # Every value each control offers, applied in turn, so each one
  # reaches every provider's URL. The corner gravities (`north_east`
  # and the rest) are left out: image_components 0.3.0's Cloudflare
  # projector writes them as `gravity=north_east`, which the Cloudflare
  # grammar does not have, so image_plug refuses that URL. Add them
  # once the projector emits coordinates for them.
  @control_values [
    {"width", "300"},
    {"height", "200"},
    {"dpr", "2"},
    {"fit", "contain"},
    {"fit", "crop"},
    {"fit", "pad"},
    {"fit", "scale_down"},
    {"fit", "squeeze"},
    {"fit", "cover"},
    {"gravity", "auto"},
    {"gravity", "face"},
    {"gravity", "north"},
    {"gravity", "south"},
    {"gravity", "east"},
    {"gravity", "west"},
    {"gravity", "center"},
    {"face_zoom", "0.5"},
    {"format", "jpeg"},
    {"format", "png"},
    {"format", "webp"},
    {"format", "avif"},
    {"format", "auto"},
    {"quality", "40"},
    {"metadata", "keep"},
    {"metadata", "none"},
    {"blur", "3"},
    {"sharpen", "2"},
    {"brightness", "1.3"},
    {"contrast", "0.7"},
    {"saturation", "0"},
    {"gamma", "1.8"},
    {"vignette", "0.6"},
    {"tint", "#ff8000"}
  ]

  @invalid_tints ["#zzzzzz", "#-1-2-3", "#+1+2+3", "#12", "#aabbccdd", "#ffffé"]

  setup %{conn: conn} do
    {:ok, source} = Image.new(800, 600, color: :darkorange)
    {:ok, bytes} = Image.write(source, :memory, suffix: ".jpg")

    %{conn: conn, bytes: bytes}
  end

  test "mount shows the upload drop zone", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "form.ip-dropzone input[type=file]")
    refute has_element?(view, "#copy-cloudflare")
  end

  test "every URL shown after an upload renders the image", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    for provider <- @providers do
      url = provider_url(view, provider)
      response = get(build_conn(), url)

      assert response.status == 200,
             "#{provider}: GET #{url} returned #{response.status}"

      assert ["image/" <> _] = get_resp_header(response, "content-type")
      assert {:ok, image} = Image.from_binary(response.resp_body)
      assert Image.width(image) == 600
    end
  end

  test "an upload that cannot be stored shows an error", %{conn: conn, bytes: bytes} do
    original = Application.fetch_env!(:image_playground, :upload_dir)
    blocker = Path.join(Path.dirname(original), "playground_live_test_blocker")
    File.write!(blocker, "")
    Application.put_env(:image_playground, :upload_dir, Path.join(blocker, "uploads"))

    on_exit(fn ->
      Application.put_env(:image_playground, :upload_dir, original)
      File.rm(blocker)
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    {result, log} =
      ExUnit.CaptureLog.with_log(fn ->
        view
        |> file_input("form.ip-dropzone", :source_image, [
          %{name: "playground_live_test.jpg", content: bytes, type: "image/jpeg"}
        ])
        |> render_upload("playground_live_test.jpg")
      end)

    assert result =~ "The upload could not be saved"
    assert log =~ "upload not stored"
    refute has_element?(view, "#copy-cloudflare")
  end

  test "every control value renders through every provider", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    for {control, value} <- @control_values, provider <- @providers do
      change_control(view, control, value)
      url = provider_url(view, provider)
      response = get(build_conn(), url)

      assert response.status == 200, "#{control}=#{value}, #{provider}: #{url}"

      assert Plug.Conn.get_resp_header(response, "x-image-plug-error") == [],
             "#{control}=#{value}, #{provider}: #{url}"

      assert {:ok, _image} = Image.from_binary(response.resp_body)
    end
  end

  test "changing the width control changes the rendered image", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    view
    |> element("form[phx-change=update_control]")
    |> render_change(%{"_target" => ["width"], "width" => "300"})

    response = get(build_conn(), provider_url(view, "cloudflare"))

    assert response.status == 200
    assert {:ok, image} = Image.from_binary(response.resp_body)
    assert Image.width(image) == 300
  end

  test "a tint from the colour picker reaches the imgix URL", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    change_control(view, "tint", "#FF8000")

    assert provider_url(view, "imgix") =~ "monochrome=ff8000"
  end

  test "a malformed tint leaves the tint unchanged", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)
    change_control(view, "tint", "#ff8000")

    for tint <- @invalid_tints do
      change_control(view, "tint", tint)

      assert provider_url(view, "imgix") =~ "monochrome=ff8000",
             "tint #{inspect(tint)} changed the imgix URL"
    end
  end

  test "a list or map sent for any control is treated as an empty value", %{
    conn: conn,
    bytes: bytes
  } do
    view = upload(conn, bytes)

    for control <- @controls, value <- [["300"], %{"value" => "300"}] do
      change_control(view, control, "")
      empty = Enum.map(@providers, &provider_url(view, &1))

      change_control(view, control, value)

      assert Enum.map(@providers, &provider_url(view, &1)) == empty,
             "#{control} = #{inspect(value)} differs from an empty value"
    end
  end

  defp change_control(view, control, value) do
    view
    |> element("form[phx-change=update_control]")
    |> render_change(%{"_target" => [control], control => value})
  end

  defp upload(conn, bytes) do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> file_input("form.ip-dropzone", :source_image, [
      %{name: "playground_live_test.jpg", content: bytes, type: "image/jpeg"}
    ])
    |> render_upload("playground_live_test.jpg")

    assert has_element?(view, "#copy-cloudflare")
    view
  end

  # Each URL row carries its URL in the copy button's `data-copy-text`.
  defp provider_url(view, provider) do
    [url] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#copy-#{provider}")
      |> LazyHTML.attribute("data-copy-text")

    url
  end
end
