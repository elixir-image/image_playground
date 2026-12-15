defmodule ImagePlaygroundWeb.PlaygroundLiveTest do
  use ImagePlaygroundWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @providers ~w(cloudflare cloudinary imgix imagekit iiif)

  @controls ~w(width height dpr fit gravity face_zoom format quality metadata blur sharpen
               brightness contrast saturation gamma vignette tint background)

  # Every value each control offers, applied in turn, so each one
  # reaches every provider's URL.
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
    {"gravity", "north_east"},
    {"gravity", "north_west"},
    {"gravity", "south_east"},
    {"gravity", "south_west"},
    {"gravity", "center"},
    {"face_zoom", "0.5"},
    {"format", "jpeg"},
    {"format", "png"},
    {"format", "webp"},
    {"format", "avif"},
    {"format", "jxl"},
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
    {"tint", "#ff8000"},
    {"background", "#ff0000"}
  ]

  # Where each gravity should crop the quadrant source below, as the
  # mean red (the share of the left half kept) of a square `cover` crop,
  # which trims the sides, and the mean green (the share of the bottom
  # half kept) of a wide one, which trims the top and bottom.
  @gravity_crops %{
    "center" => {0.5, 0.5},
    "west" => {0.667, 0.5},
    "east" => {0.333, 0.5},
    "north" => {0.5, 0.0},
    "south" => {0.5, 1.0},
    "north_west" => {0.667, 0.0},
    "north_east" => {0.333, 0.0},
    "south_west" => {0.667, 1.0},
    "south_east" => {0.333, 1.0}
  }

  @crop_tolerance 0.04

  # IIIF is left out: its URL grammar cannot express a `cover` crop, so
  # `Image.Components.URL.iiif/2` drops `fit: :cover` and the gravity.
  @cropping_providers @providers -- ["iiif"]

  # The output size each fit should give for an 800×600 source, as
  # Cloudflare defines the fits, for a 300×300 box (smaller than the
  # source) and a 1000×1000 box (larger): `crop` and `scale_down` never
  # enlarge, `contain` keeps the aspect ratio, and the rest fill the box.
  @fit_sizes %{
    "contain" => %{{300, 300} => {300, 225}, {1000, 1000} => {1000, 750}},
    "scale_down" => %{{300, 300} => {300, 225}, {1000, 1000} => {800, 600}},
    "cover" => %{{300, 300} => {300, 300}, {1000, 1000} => {1000, 1000}},
    "crop" => %{{300, 300} => {300, 300}, {1000, 1000} => {800, 600}},
    "pad" => %{{300, 300} => {300, 300}, {1000, 1000} => {1000, 1000}},
    "squeeze" => %{{300, 300} => {300, 300}, {1000, 1000} => {1000, 1000}}
  }

  # Where a provider's grammar cannot express a fit, the size
  # image_components documents for it instead. IIIF cannot crop or pad,
  # so `cover`, `crop` and `pad` fit the whole image within the box
  # (`cover` may enlarge, the others never do). ImageKit has no cover
  # that never enlarges, so `crop` is written as a cover. imgix has no
  # exact `crop` either; it is written as `fit=min`, which never
  # enlarges but always crops to the box's aspect ratio.
  @fit_size_limits %{
    {"iiif", "cover", {300, 300}} => {300, 225},
    {"iiif", "cover", {1000, 1000}} => {1000, 750},
    {"iiif", "crop", {300, 300}} => {300, 225},
    {"iiif", "crop", {1000, 1000}} => {800, 600},
    {"iiif", "pad", {300, 300}} => {300, 225},
    {"iiif", "pad", {1000, 1000}} => {800, 600},
    {"imagekit", "crop", {1000, 1000}} => {1000, 1000},
    {"imgix", "crop", {1000, 1000}} => {600, 600}
  }

  # The colour a `pad` fills its bars with: white without a pad colour,
  # else the colour chosen. IIIF is left out because it cannot pad.
  @pad_colours [
    {"#ffffff", [255, 255, 255]},
    {"#ff0000", [255, 0, 0]},
    {"#00ff80", [0, 255, 128]}
  ]

  @pad_tolerance 8

  @padding_providers @providers -- ["iiif"]

  # A `pad` box larger than the 800×600 source. Every provider enlarges
  # the image to fit the box, 1000×750 with bars above and below; on
  # Cloudflare that is what the live CDN does, though it documents that
  # `fit=pad` does not enlarge. Each point is `{x, y, padded?}`: the
  # middle, then the left, right, top and bottom edge.
  @large_pad_points [
    {500, 500, false},
    {50, 500, false},
    {950, 500, false},
    {500, 100, true},
    {500, 900, true}
  ]

  @invalid_tints ["#zzzzzz", "#-1-2-3", "#+1+2+3", "#12", "#aabbccdd", "#ffffé"]

  setup %{conn: conn} do
    {:ok, source} = Image.new(800, 600, color: :darkorange)
    {:ok, bytes} = Image.write(source, :memory, suffix: ".jpg")

    %{conn: conn, bytes: bytes}
  end

  test "mount shows the upload drop zone", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#upload-form input[type=file]")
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
        |> file_input("#upload-form", :source_image, [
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

  test "each gravity crops where it says through every provider", %{conn: conn} do
    view = upload(conn, quadrant_source())
    change_control(view, "fit", "cover")
    change_control(view, "format", "png")

    mismatches =
      for {gravity, {expected_red, expected_green}} <- @gravity_crops,
          provider <- @cropping_providers,
          {shape, {width, height}} <- [square: {200, 200}, wide: {300, 100}],
          {red, green} = crop_position(view, provider, gravity, width, height),
          expected = if(shape == :square, do: {expected_red, 0.5}, else: {0.5, expected_green}),
          not close?({red, green}, expected) do
        "#{provider} #{gravity} #{shape}: got #{inspect({red, green})}, expected #{inspect(expected)}"
      end

    assert mismatches == [], Enum.join(mismatches, "\n")
  end

  test "each fit gives the same output size through every provider", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    mismatches =
      for {fit, sizes} <- @fit_sizes,
          {box, size} <- sizes,
          provider <- @providers,
          expected = Map.get(@fit_size_limits, {provider, fit, box}, size),
          {width, height} = box,
          actual = fit_size(view, provider, fit, width, height),
          actual != expected do
        "#{provider} fit=#{fit} #{width}x#{height}: got #{inspect(actual)}, expected #{inspect(expected)}"
      end

    assert mismatches == [], Enum.join(mismatches, "\n")
  end

  test "each pad fills its bars with the pad colour through every provider", %{conn: conn} do
    {:ok, source} = Image.new(800, 600, color: [0, 0, 255])
    {:ok, bytes} = Image.write(source, :memory, suffix: ".png")
    view = upload(conn, bytes)

    change_control(view, "fit", "pad")
    change_control(view, "format", "png")
    change_control(view, "width", "300")
    change_control(view, "height", "150")

    mismatches =
      for {hex, expected} <- @pad_colours,
          provider <- @padding_providers,
          {bar, middle} = pad_pixels(view, provider, hex),
          not (near?(bar, expected) and near?(middle, [0, 0, 255])) do
        "#{provider} pad #{hex}: bar #{inspect(bar)}, middle #{inspect(middle)}"
      end

    assert mismatches == [], Enum.join(mismatches, "\n")
  end

  test "a pad larger than the source enlarges the image", %{
    conn: conn
  } do
    {:ok, source} = Image.new(800, 600, color: [0, 0, 255])
    {:ok, bytes} = Image.write(source, :memory, suffix: ".png")
    view = upload(conn, bytes)

    change_control(view, "fit", "pad")
    change_control(view, "format", "png")
    change_control(view, "width", "1000")
    change_control(view, "height", "1000")
    change_control(view, "background", "#ff0000")

    mismatches =
      for provider <- @padding_providers,
          image = rendered_image(view, provider),
          {x, y, padded?} <- @large_pad_points,
          expected = if(padded?, do: [255, 0, 0], else: [0, 0, 255]),
          pixel = opaque_pixel(image, x, y),
          not (Image.width(image) == 1000 and Image.height(image) == 1000 and
                 near?(pixel, expected)) do
        "#{provider} pad at (#{x}, #{y}): got #{inspect(pixel)} in " <>
          "#{Image.width(image)}x#{Image.height(image)}, expected #{inspect(expected)}"
      end

    assert mismatches == [], Enum.join(mismatches, "\n")
  end

  test "changing the width control changes the rendered image", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    view
    |> element("#control-form")
    |> render_change(%{"_target" => ["width"], "width" => "300"})

    response = get(build_conn(), provider_url(view, "cloudflare"))

    assert response.status == 200
    assert {:ok, image} = Image.from_binary(response.resp_body)
    assert Image.width(image) == 300
  end

  test "only the IIIF row notes the operations its URL drops", %{conn: conn, bytes: bytes} do
    view = upload(conn, bytes)

    assert view
           |> element("#iiif-dropped-note")
           |> render() =~ "no cover crop, gravity"

    assert view
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#iiif-dropped-note")
           |> Enum.count() == 1
  end

  test "a jxl format is named only by the Cloudinary and imgix URLs", %{
    conn: conn,
    bytes: bytes
  } do
    view = upload(conn, bytes)
    change_control(view, "format", "jxl")

    assert provider_url(view, "cloudinary") =~ "f_jxl"
    assert provider_url(view, "imgix") =~ "fm=jxl"
    refute provider_url(view, "cloudflare") =~ "jxl"
    refute provider_url(view, "imagekit") =~ "jxl"
    assert provider_url(view, "iiif") =~ ~r/default\.jpg$/
    assert has_element?(view, "#jxl-format-note")
  end

  test "a jxl URL is served as JPEG XL where libvips writes it, otherwise as WebP", %{
    conn: conn,
    bytes: bytes
  } do
    view = upload(conn, bytes)
    change_control(view, "format", "jxl")

    for provider <- ~w(cloudinary imgix) do
      response =
        build_conn()
        |> put_req_header("accept", "image/jxl,image/webp,image/*")
        |> get(provider_url(view, provider))

      assert response.status == 200

      if Image.encodes?(:jxl) do
        assert ["image/jxl" <> _] = get_resp_header(response, "content-type")
        assert get_resp_header(response, "x-image-plug-format-fallback") == []
      else
        assert ["image/webp" <> _] = get_resp_header(response, "content-type")
        assert get_resp_header(response, "x-image-plug-format-fallback") == ["jxl->webp"]
        assert view |> element("#jxl-format-note") |> render() =~ "serves those as WebP"
      end
    end
  end

  test "a jxl picture source is added only on Cloudinary and imgix", %{
    conn: conn,
    bytes: bytes
  } do
    view = upload(conn, bytes)

    view
    |> element("button[phx-value-mode=picture]")
    |> render_click()

    view
    |> element("button[phx-value-format=jxl]")
    |> render_click()

    for {provider, jxl_source?} <- [
          {"cloudinary", true},
          {"imgix", true},
          {"cloudflare", false},
          {"imagekit", false},
          {"iiif", false}
        ] do
      view
      |> element("button[phx-value-cdn=#{provider}]")
      |> render_click()

      assert has_element?(view, "picture source[type='image/jxl']") == jxl_source?,
             "#{provider}: expected a JPEG XL source: #{jxl_source?}"
    end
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
    |> element("#control-form")
    |> render_change(%{"_target" => [control], control => value})
  end

  defp upload(conn, bytes) do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> file_input("#upload-form", :source_image, [
      %{name: "playground_live_test.jpg", content: bytes, type: "image/jpeg"}
    ])
    |> render_upload("playground_live_test.jpg")

    assert has_element?(view, "#copy-cloudflare")
    view
  end

  # 800×600: red marks the left half and green the bottom half, so a
  # crop's mean red and green say which part of the source it kept.
  defp quadrant_source do
    {:ok, image} = Image.new(800, 600, color: [0, 0, 0])
    {:ok, image} = Image.Draw.rect(image, 0, 0, 400, 300, color: [255, 0, 0])
    {:ok, image} = Image.Draw.rect(image, 0, 300, 400, 300, color: [255, 255, 0])
    {:ok, image} = Image.Draw.rect(image, 400, 300, 400, 300, color: [0, 255, 0])
    {:ok, bytes} = Image.write(image, :memory, suffix: ".jpg", quality: 100)
    bytes
  end

  defp crop_position(view, provider, gravity, width, height) do
    change_control(view, "width", Integer.to_string(width))
    change_control(view, "height", Integer.to_string(height))
    change_control(view, "gravity", gravity)

    response = get(build_conn(), provider_url(view, provider))
    {:ok, image} = Image.from_binary(response.resp_body)
    {:ok, [red, green | _]} = Image.average(image)

    {Float.round(red / 255, 3), Float.round(green / 255, 3)}
  end

  defp fit_size(view, provider, fit, width, height) do
    change_control(view, "fit", fit)
    change_control(view, "width", Integer.to_string(width))
    change_control(view, "height", Integer.to_string(height))

    response = get(build_conn(), provider_url(view, provider))
    {:ok, image} = Image.from_binary(response.resp_body)

    {Image.width(image), Image.height(image)}
  end

  # A 300×150 pad of a 4:3 source keeps a 200×150 image in the middle
  # and fills a 50-pixel bar at each side. A transparent pixel counts as
  # unpainted, so the result is that pixel's colour flattened on black.
  defp pad_pixels(view, provider, hex) do
    change_control(view, "background", hex)
    image = rendered_image(view, provider)

    {opaque_pixel(image, 10, 75), opaque_pixel(image, 150, 75)}
  end

  defp rendered_image(view, provider) do
    response = get(build_conn(), provider_url(view, provider))
    {:ok, image} = Image.from_binary(response.resp_body)
    image
  end

  defp opaque_pixel(image, x, y) do
    case Image.get_pixel(image, x, y) do
      {:ok, [red, green, blue, alpha]} -> Enum.map([red, green, blue], &round(&1 * alpha / 255))
      {:ok, [red, green, blue]} -> [red, green, blue]
    end
  end

  defp near?(pixel, expected) do
    pixel
    |> Enum.zip(expected)
    |> Enum.all?(fn {actual, wanted} -> abs(actual - wanted) <= @pad_tolerance end)
  end

  defp close?({red, green}, {expected_red, expected_green}) do
    abs(red - expected_red) <= @crop_tolerance and abs(green - expected_green) <= @crop_tolerance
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
