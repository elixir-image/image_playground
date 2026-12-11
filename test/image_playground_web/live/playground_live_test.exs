defmodule ImagePlaygroundWeb.PlaygroundLiveTest do
  use ImagePlaygroundWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @providers ~w(cloudflare cloudinary imgix imagekit iiif)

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
