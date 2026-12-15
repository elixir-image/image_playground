defmodule ImagePlaygroundWeb.PlaygroundLive do
  @moduledoc """
  The single LiveView that drives the playground.

  ## State machine

  Three high-level states:

  * **`:idle`** — no upload yet. The drop zone fills the
    viewport.

  * **`:processing`** — the upload is being copied into the
    content-addressed store. Brief; transitions to
    `:ready` as soon as the file lands.

  * **`:ready`** — an image is loaded. Controls, URL panel,
    code panel, and live preview render.

  ## Source of truth

  `socket.assigns.pipeline` is a `%Image.Plug.Pipeline{}` — the
  same struct the four CDN providers parse URLs into and the
  same struct image_components projects URLs out of. Every
  control event mutates this single struct; everything
  downstream (URLs, code snippet, live preview) projects
  from it.
  """
  use ImagePlaygroundWeb, :live_view

  # Bring `<.image>` and `<.picture>` into scope. The same call
  # renders the live preview AND drives the HEEx snippet that
  # the right-hand panel shows — they cannot drift.
  import Image.Components, only: [image: 1, picture: 1]

  alias Image.Components.URL
  alias Image.Plug.Pipeline
  alias Image.Plug.Pipeline.Operations
  alias ImagePlayground.Uploads

  require Logger

  @max_upload_bytes 10_000_000
  @accept ~w(.jpg .jpeg .png .gif .webp .avif)
  @output_formats ~w(auto jpeg png webp avif jxl)a
  @picture_formats ~w(avif webp jxl jpeg png)a

  # The CDNs whose URL grammar names JPEG XL (Cloudinary `f_jxl`, imgix
  # `fm=jxl`). The others leave the format out, and IIIF writes `jpg`.
  @jxl_providers [:cloudinary, :imgix]

  defguardp is_hex_digit(character)
            when character in ?0..?9 or character in ?a..?f or character in ?A..?F

  @impl true
  def mount(_params, _session, socket) do
    jxl_decodes? = Image.decodes?(:jxl)

    {:ok,
     socket
     |> assign(:state, :idle)
     |> assign(:source, nil)
     |> assign(:pipeline, fresh_pipeline())
     |> assign(:selected_cdn, :cloudflare)
     |> assign(:store_error, nil)
     # `:image` renders a single `<img>`; `:picture` renders a
     # `<picture>` with one `<source>` per format in `:picture_formats`
     # plus a fallback `<img>`.
     |> assign(:render_mode, :image)
     |> assign(:picture_formats, [:avif, :webp])
     # Whether this server's libvips writes JPEG XL. Where it does not,
     # image_plug serves an explicit `jxl` request as WebP.
     |> assign(:jxl_encodes?, Image.encodes?(:jxl))
     # Uploads accept JPEG XL only where libvips can decode it.
     |> assign(:jxl_decodes?, jxl_decodes?)
     |> allow_upload(:source_image,
       accept: accepted_extensions(jxl_decodes?),
       max_entries: 1,
       max_file_size: @max_upload_bytes,
       auto_upload: true,
       progress: &handle_progress/3
     )}
  end

  @impl true
  def handle_event("validate", _params, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("clear_source", _params, socket) do
    {:noreply,
     socket
     |> assign(:state, :idle)
     |> assign(:store_error, nil)
     |> assign(:source, nil)
     |> assign(:pipeline, fresh_pipeline())}
  end

  @impl true
  def handle_event("select_cdn", %{"cdn" => cdn}, socket) do
    {:noreply,
     assign(
       socket,
       :selected_cdn,
       parse_atom(cdn, ~w(cloudflare cloudinary imgix imagekit iiif)a) || :cloudflare
     )}
  end

  @impl true
  def handle_event("set_render_mode", %{"mode" => mode}, socket) do
    new_mode = parse_atom(mode, ~w(image picture)a) || :image
    {:noreply, assign(socket, :render_mode, new_mode)}
  end

  @impl true
  def handle_event("toggle_picture_format", %{"format" => fmt}, socket) do
    atom = parse_atom(fmt, @picture_formats)

    new_formats =
      cond do
        is_nil(atom) -> socket.assigns.picture_formats
        atom in socket.assigns.picture_formats -> socket.assigns.picture_formats -- [atom]
        true -> socket.assigns.picture_formats ++ [atom]
      end

    {:noreply, assign(socket, :picture_formats, new_formats)}
  end

  @impl true
  def handle_event("update_control", params, socket) do
    pipeline = update_pipeline(socket.assigns.pipeline, params)
    {:noreply, assign(socket, :pipeline, pipeline)}
  end

  # ---- single-source control mutation ----------------------------
  #
  # Each rendered control posts a `phx-change="update_control"`
  # event with `name=<field>` and `value=<new>`. We dispatch on
  # the field name and mutate the corresponding operation or output
  # field on the pipeline. Unknown fields are ignored so the
  # form can carry hidden inputs (CSRF, etc.) without blowing
  # up.

  defp update_pipeline(pipeline, %{"_target" => [field]} = params) do
    apply_field(pipeline, field, Map.get(params, field))
  end

  defp update_pipeline(pipeline, _) do
    pipeline
  end

  defp apply_field(pipeline, "width", value) do
    put_resize(pipeline, :width, parse_int(value))
  end

  defp apply_field(pipeline, "height", value) do
    put_resize(pipeline, :height, parse_int(value))
  end

  defp apply_field(pipeline, "fit", value) do
    put_resize(pipeline, :fit, parse_atom(value, ~w(contain cover crop pad scale_down squeeze)a))
  end

  defp apply_field(pipeline, "gravity", value) do
    put_resize(
      pipeline,
      :gravity,
      parse_atom(
        value,
        ~w(center auto face north south east west north_east north_west south_east south_west)a
      )
    )
  end

  defp apply_field(pipeline, "dpr", value) do
    put_resize(pipeline, :dpr, parse_int(value) || 1)
  end

  defp apply_field(pipeline, "face_zoom", value) do
    put_resize(pipeline, :face_zoom, parse_float(value) || 0.0)
  end

  defp apply_field(pipeline, "format", value) do
    put_format(pipeline, :type, parse_atom(value, @output_formats) || :auto)
  end

  defp apply_field(pipeline, "quality", value) do
    put_format(pipeline, :quality, parse_int(value) || 80)
  end

  defp apply_field(pipeline, "metadata", value) do
    put_format(pipeline, :metadata, parse_atom(value, ~w(keep none copyright)a) || :copyright)
  end

  defp apply_field(pipeline, "blur", value) do
    put_operation(pipeline, %Operations.Blur{sigma: parse_float(value) || 0.0})
  end

  defp apply_field(pipeline, "sharpen", value) do
    put_operation(pipeline, %Operations.Sharpen{sigma: parse_float(value) || 0.0})
  end

  defp apply_field(pipeline, "brightness", value) do
    put_adjust(pipeline, :brightness, parse_float(value) || 1.0)
  end

  defp apply_field(pipeline, "contrast", value) do
    put_adjust(pipeline, :contrast, parse_float(value) || 1.0)
  end

  defp apply_field(pipeline, "saturation", value) do
    put_adjust(pipeline, :saturation, parse_float(value) || 1.0)
  end

  defp apply_field(pipeline, "gamma", value) do
    put_adjust(pipeline, :gamma, parse_float(value) || 1.0)
  end

  defp apply_field(pipeline, "vignette", value) do
    put_operation(pipeline, %Operations.Vignette{strength: parse_float(value) || 0.0})
  end

  defp apply_field(pipeline, "tint", value) do
    put_tint(pipeline, value)
  end

  defp apply_field(pipeline, "background", value) do
    put_background(pipeline, value)
  end

  defp apply_field(pipeline, _, _) do
    pipeline
  end

  # Tint takes a hex colour like `#aabbcc` from a `<input type="color">`.
  # Drop the operation when the picker is in the unset state.
  defp put_tint(pipeline, "#000000") do
    drop_operation(pipeline, Operations.Tint)
  end

  defp put_tint(pipeline, "") do
    drop_operation(pipeline, Operations.Tint)
  end

  defp put_tint(pipeline, nil) do
    drop_operation(pipeline, Operations.Tint)
  end

  defp put_tint(pipeline, "#" <> _ = hex) do
    case hex_to_rgb(hex) do
      {:ok, rgb} -> put_operation(pipeline, %Operations.Tint{color: rgb})
      :error -> pipeline
    end
  end

  defp put_tint(pipeline, _) do
    pipeline
  end

  # The pad colour takes a hex colour like `#aabbcc` from a
  # `<input type="color">`. White is every provider's default padding,
  # so white (or an empty value) drops the operation.
  defp put_background(pipeline, "") do
    drop_operation(pipeline, Operations.Background)
  end

  defp put_background(pipeline, nil) do
    drop_operation(pipeline, Operations.Background)
  end

  defp put_background(pipeline, "#" <> _ = hex) do
    case hex_to_rgb(hex) do
      {:ok, _rgb} -> put_background_color(pipeline, String.downcase(hex))
      :error -> pipeline
    end
  end

  defp put_background(pipeline, _) do
    pipeline
  end

  defp put_background_color(pipeline, "#ffffff") do
    drop_operation(pipeline, Operations.Background)
  end

  defp put_background_color(pipeline, hex) do
    put_operation(pipeline, %Operations.Background{color: hex})
  end

  defp drop_operation(pipeline, module) do
    {_old, others} = pop_operation(pipeline.operations, module)
    %{pipeline | operations: others}
  end

  # A colour picker sends `#rrggbb`. Anything else, including signed
  # or non-hex digits that `String.to_integer/2` would accept or raise
  # on, is refused, so a crafted event cannot crash the LiveView.
  defp hex_to_rgb("#" <> <<red::binary-2, green::binary-2, blue::binary-2>>) do
    with {:ok, red} <- hex_byte(red),
         {:ok, green} <- hex_byte(green),
         {:ok, blue} <- hex_byte(blue) do
      {:ok, [red, green, blue]}
    end
  end

  defp hex_to_rgb(_hex) do
    :error
  end

  defp hex_byte(<<high, low>> = byte) when is_hex_digit(high) and is_hex_digit(low) do
    {:ok, String.to_integer(byte, 16)}
  end

  defp hex_byte(_byte) do
    :error
  end

  defp parse_int("") do
    nil
  end

  defp parse_int(nil) do
    nil
  end

  defp parse_int(string) when is_binary(string) do
    case Integer.parse(string) do
      {integer, _rest} -> integer
      :error -> nil
    end
  end

  defp parse_int(number) when is_integer(number) do
    number
  end

  # A crafted event can send a list or a map for any control.
  defp parse_int(_other) do
    nil
  end

  defp parse_float("") do
    nil
  end

  defp parse_float(nil) do
    nil
  end

  defp parse_float(string) when is_binary(string) do
    case Float.parse(string) do
      {float, _rest} -> float
      :error -> nil
    end
  end

  defp parse_float(number) when is_number(number) do
    number * 1.0
  end

  defp parse_float(_other) do
    nil
  end

  defp parse_atom("", _allowed) do
    nil
  end

  defp parse_atom(nil, _allowed) do
    nil
  end

  defp parse_atom(string, allowed) when is_binary(string) do
    Enum.find(allowed, fn atom -> Atom.to_string(atom) == string end)
  end

  defp parse_atom(_other, _allowed) do
    nil
  end

  # ---- IR mutators ------------------------------------------------

  defp put_resize(pipeline, field, value) do
    {resize, others} = pop_operation(pipeline.operations, Operations.Resize)
    resize = Map.put(resize || %Operations.Resize{}, field, value)
    %{pipeline | operations: [resize | others]}
  end

  defp put_adjust(pipeline, field, value) do
    {adjust, others} = pop_operation(pipeline.operations, Operations.Adjust)
    adjust = Map.put(adjust || %Operations.Adjust{}, field, value)
    %{pipeline | operations: [adjust | others]}
  end

  defp put_format(pipeline, field, value) do
    output = Map.put(pipeline.output || %Operations.Format{}, field, value)
    %{pipeline | output: output}
  end

  # Insert / replace a single-instance operation (Blur, Sharpen, etc.).
  defp put_operation(pipeline, %module{} = operation) do
    {_old, others} = pop_operation(pipeline.operations, module)
    %{pipeline | operations: [operation | others]}
  end

  defp pop_operation(operations, module) do
    {match, rest} =
      Enum.split_with(operations, fn operation -> operation.__struct__ == module end)

    {List.first(match), rest}
  end

  defp handle_progress(:source_image, %{done?: true} = entry, socket) do
    # `consume_uploaded_entry/3` needs `{:ok, value}` from the callback
    # and returns `value`, here the result of `Uploads.store_path/2`.
    stored =
      consume_uploaded_entry(socket, entry, fn %{path: temporary_path} ->
        {:ok, Uploads.store_path(temporary_path, entry.client_name)}
      end)

    case stored do
      {:ok, stored_upload} ->
        {:noreply,
         socket
         |> assign(:state, :ready)
         |> assign(:store_error, nil)
         |> assign(:source, build_source(stored_upload))
         |> assign(:pipeline, fresh_pipeline())}

      {:error, error} ->
        Logger.error("image_playground: upload not stored: " <> Exception.message(error))
        {:noreply, assign(socket, :store_error, "The upload could not be saved; try again.")}
    end
  end

  defp handle_progress(:source_image, _entry, socket) do
    {:noreply, socket}
  end

  # Public so the rest of the LiveView (and tests) build sources
  # the same way. Lives inline rather than under a separate module
  # because no other caller needs it.
  defp build_source(%{filename: filename, size: size, path: path}) do
    %{
      filename: filename,
      path: "/" <> filename,
      url: "/uploads/" <> filename,
      size: size,
      disk_path: path
    }
  end

  defp fresh_pipeline do
    %Pipeline{
      operations: [%Operations.Resize{width: 600, fit: :contain}],
      output: %Operations.Format{type: :auto, quality: 80}
    }
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div style="min-height:100vh">
      <header style="position:sticky;top:0;z-index:10;background:var(--ip-surface);border-bottom:1px solid var(--ip-border);padding:12px 20px;">
        <div style="max-width:1400px;margin:0 auto;display:flex;align-items:center;justify-content:space-between;gap:16px;">
          <div style="display:flex;align-items:center;gap:10px;">
            <img
              src={~p"/images/logo.jpg"}
              alt=""
              width="28"
              height="28"
              style="display:block;border-radius:6px;"
            />
            <h1 style="margin:0;font-size:16px;font-weight:600;letter-spacing:0.01em;">
              <a
                href="https://github.com/elixir-image"
                target="_blank"
                rel="noopener"
                class="ip-heading-link"
                phx-no-format
              >Image</a>
              <a
                href="https://github.com/elixir-image/image_playground"
                target="_blank"
                rel="noopener"
                class="ip-heading-link"
                phx-no-format
              >Playground</a>
            </h1>
          </div>
          <p class="ip-text-dim" style="margin:0;font-size:13px;">
            Drop an image, tweak transforms, copy URLs and HEEx.
          </p>
        </div>
      </header>

      <main style="max-width:1400px;margin:0 auto;padding:24px 20px;">
        <%= case @state do %>
          <% :idle -> %>
            {render_drop_zone(assigns)}
          <% :ready -> %>
            {render_workbench(assigns)}
        <% end %>
      </main>
    </div>
    """
  end

  defp render_drop_zone(assigns) do
    assigns = assign(assigns, :uploading_entry, List.first(assigns.uploads.source_image.entries))

    ~H"""
    <form
      id="upload-form"
      phx-change="validate"
      phx-submit="validate"
      phx-drop-target={@uploads.source_image.ref}
      class="ip-dropzone"
    >
      <label for={@uploads.source_image.ref} style="cursor:pointer;display:block;">
        <%= if @uploading_entry do %>
          <div style="font-size:28px;font-weight:600;margin-bottom:12px;">
            Uploading {@uploading_entry.client_name}
          </div>
          <div class="ip-text-dim" style="font-size:13px;margin-bottom:24px;">
            {format_bytes(@uploading_entry.client_size)} · {@uploading_entry.progress}%
          </div>
          <div style="height:6px;background:var(--ip-border);border-radius:3px;overflow:hidden;max-width:320px;margin:0 auto;">
            <div style={"height:100%;background:var(--ip-accent);width:#{@uploading_entry.progress}%;transition:width 120ms linear;"}>
            </div>
          </div>
        <% else %>
          <div style="font-size:28px;font-weight:600;margin-bottom:12px;">Drop an image here</div>
          <div class="ip-text-dim" style="font-size:13px;margin-bottom:24px;">
            or click to choose a file — {accepted_formats_text(@jxl_decodes?)} up to 10 MB
          </div>
          <div style="display:inline-block;padding:8px 20px;border-radius:8px;background:var(--ip-accent);color:#0b0d10;font-weight:600;font-size:13px;">
            Choose file
          </div>
        <% end %>
        <.live_file_input upload={@uploads.source_image} class="hidden" />
      </label>

      <div
        :for={err <- upload_errors(@uploads.source_image)}
        style="color:#ef4444;font-size:13px;margin-top:16px;"
      >
        {error_to_string(err, @jxl_decodes?)}
      </div>

      <div :if={@store_error} style="color:#ef4444;font-size:13px;margin-top:16px;">
        {@store_error}
      </div>
    </form>
    """
  end

  defp render_workbench(assigns) do
    pipeline = assigns.pipeline
    source_path = assigns.source.path

    # The same per-provider URL is used for the URL panel row and
    # — when its row is selected — by the rendered `<.image>`
    # below. Each is built with its mount path as `:host` so the
    # forwarded `image_plug` mounts (see router.ex) match what
    # the projector emits.
    cdn_urls = [
      {:cloudflare, "Cloudflare",
       URL.cloudflare(pipeline, source_path: source_path, host: provider_host(:cloudflare))},
      {:cloudinary, "Cloudinary",
       URL.cloudinary(pipeline, source_path: source_path, host: provider_host(:cloudinary))},
      {:imgix, "imgix",
       URL.imgix(pipeline, source_path: source_path, host: provider_host(:imgix))},
      {:imagekit, "ImageKit",
       URL.imagekit(pipeline, source_path: source_path, host: provider_host(:imagekit))},
      {:iiif, "IIIF", URL.iiif(pipeline, source_path: source_path, host: provider_host(:iiif))}
    ]

    selected_url =
      case List.keyfind(cdn_urls, assigns.selected_cdn, 0) do
        {_id, _label, url} -> url
        nil -> elem(hd(cdn_urls), 2)
      end

    image_attrs = pipeline_to_image_attrs(pipeline)

    assigns =
      assigns
      |> assign(:cdn_urls, cdn_urls)
      |> assign(:preview_url, selected_url)
      |> assign(:image_attrs, image_attrs)
      |> assign(:provider_host, provider_host(assigns.selected_cdn))
      |> assign(
        :heex_snippet,
        heex_snippet(
          assigns.render_mode,
          image_attrs,
          source_path,
          assigns.selected_cdn,
          assigns.picture_formats
        )
      )

    ~H"""
    <div style="display:grid;grid-template-columns:320px 1fr;gap:24px;">
      <aside style="display:flex;flex-direction:column;gap:16px;">
        {render_source_card(assigns)}
        {render_render_mode_card(assigns)}
        {render_controls(assigns)}
      </aside>

      <section style="display:flex;flex-direction:column;gap:24px;min-width:0;">
        {render_preview(assigns)}
        {render_code_panel(assigns)}
        {render_url_panel(assigns)}
      </section>
    </div>
    """
  end

  # ---- pipeline value readers (for control defaults) -------------

  defp current_resize(pipeline) do
    Enum.find(pipeline.operations, %Operations.Resize{}, fn operation ->
      operation.__struct__ == Operations.Resize
    end)
  end

  defp current_adjust(pipeline) do
    Enum.find(pipeline.operations, %Operations.Adjust{}, fn operation ->
      operation.__struct__ == Operations.Adjust
    end)
  end

  defp current_operation(pipeline, module, default) do
    Enum.find(pipeline.operations, default, fn operation -> operation.__struct__ == module end)
  end

  defp current_format(%Pipeline{output: nil}) do
    %Operations.Format{type: :auto, quality: 80}
  end

  defp current_format(%Pipeline{output: f}) do
    f
  end

  defp render_controls(assigns) do
    assigns =
      assigns
      |> assign(:resize, current_resize(assigns.pipeline))
      |> assign(:adjust, current_adjust(assigns.pipeline))
      |> assign(:format, current_format(assigns.pipeline))
      |> assign(:output_formats, @output_formats)
      |> assign(
        :blur,
        current_operation(assigns.pipeline, Operations.Blur, %Operations.Blur{sigma: 0.0})
      )
      |> assign(
        :sharpen,
        current_operation(assigns.pipeline, Operations.Sharpen, %Operations.Sharpen{sigma: 0.0})
      )
      |> assign(
        :vignette,
        current_operation(assigns.pipeline, Operations.Vignette, %Operations.Vignette{
          strength: 0.0
        })
      )
      |> assign(
        :tint,
        current_operation(assigns.pipeline, Operations.Tint, %Operations.Tint{color: "#000000"})
      )
      |> assign(
        :background,
        current_operation(assigns.pipeline, Operations.Background, %Operations.Background{
          color: "#ffffff"
        })
      )

    ~H"""
    <form
      id="control-form"
      phx-change="update_control"
      class="ip-card"
      style="display:flex;flex-direction:column;gap:18px;"
    >
      <p class="ip-section-title" style="margin:0;">Resize</p>

      <div style="display:grid;grid-template-columns:1fr 1fr;gap:12px;">
        <label style="display:block;">
          <span class="ip-text-dim" style="font-size:11px;">Width</span>
          <input
            type="number"
            name="width"
            value={@resize.width}
            min="1"
            class="ip-input"
            style="margin-top:4px;"
            phx-debounce="400"
          />
        </label>
        <label style="display:block;">
          <span class="ip-text-dim" style="font-size:11px;">Height</span>
          <input
            type="number"
            name="height"
            value={@resize.height}
            min="1"
            class="ip-input"
            style="margin-top:4px;"
            phx-debounce="400"
          />
        </label>
      </div>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Fit</span>
        <select name="fit" class="ip-select" style="margin-top:4px;">
          <option
            :for={fit_option <- ~w(contain cover crop pad scale_down squeeze)}
            value={fit_option}
            selected={to_string(@resize.fit) == fit_option}
          >
            {fit_option}
          </option>
        </select>
      </label>

      <label style="display:flex;align-items:center;gap:8px;">
        <span class="ip-text-dim" style="font-size:11px;flex:1;">Pad colour</span>
        <input
          type="color"
          name="background"
          value={@background.color}
          phx-debounce="400"
          style="background:transparent;border:1px solid var(--ip-border);border-radius:4px;height:24px;width:48px;padding:0;cursor:pointer;"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Gravity</span>
        <select name="gravity" class="ip-select" style="margin-top:4px;">
          <option
            :for={
              gravity_option <-
                ~w(center auto face north south east west north_east north_west south_east south_west)
            }
            value={gravity_option}
            selected={to_string(@resize.gravity) == gravity_option}
          >
            {gravity_option}
          </option>
        </select>
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">DPR ({@resize.dpr || 1})</span>
        <input
          type="range"
          name="dpr"
          min="1"
          max="3"
          step="1"
          value={@resize.dpr || 1}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;" title="Only takes effect with gravity=face">
        <span class="ip-text-dim" style="font-size:11px;">
          Face zoom ({float_label(@resize.face_zoom || 0.0)})
          <span :if={@resize.gravity != :face} class="ip-text-faint">— set gravity=face</span>
        </span>
        <input
          type="range"
          name="face_zoom"
          min="0"
          max="1"
          step="0.05"
          value={@resize.face_zoom || 0.0}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <p
        class="ip-section-title"
        style="margin:8px 0 0 0;padding-top:12px;border-top:1px solid var(--ip-border);"
      >
        Format
      </p>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Type</span>
        <select name="format" class="ip-select" style="margin-top:4px;">
          <option
            :for={format_option <- @output_formats}
            value={format_option}
            selected={@format.type == format_option}
          >
            {format_option_label(format_option, @jxl_encodes?)}
          </option>
        </select>
      </label>

      <p
        :if={@format.type == :jxl}
        id="jxl-format-note"
        class="ip-text-faint"
        style="margin:0;font-size:11px;"
      >
        {jxl_format_note(@jxl_encodes?)}
      </p>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Quality ({@format.quality || 80})</span>
        <input
          type="range"
          name="quality"
          min="1"
          max="100"
          step="1"
          value={@format.quality || 80}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Metadata</span>
        <select name="metadata" class="ip-select" style="margin-top:4px;">
          <option
            :for={metadata_option <- ~w(keep none copyright)}
            value={metadata_option}
            selected={to_string(@format.metadata) == metadata_option}
          >
            {metadata_option}
          </option>
        </select>
      </label>

      <p
        class="ip-section-title"
        style="margin:8px 0 0 0;padding-top:12px;border-top:1px solid var(--ip-border);"
      >
        Effects
      </p>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Blur σ ({float_label(@blur.sigma)})</span>
        <input
          type="range"
          name="blur"
          min="0"
          max="50"
          step="0.5"
          value={@blur.sigma}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">
          Sharpen σ ({float_label(@sharpen.sigma)})
        </span>
        <input
          type="range"
          name="sharpen"
          min="0"
          max="10"
          step="0.1"
          value={@sharpen.sigma}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <p
        class="ip-section-title"
        style="margin:8px 0 0 0;padding-top:12px;border-top:1px solid var(--ip-border);"
      >
        Stylize
      </p>
      <p class="ip-text-faint" style="margin:0;font-size:10px;line-height:1.4;">
        Vignette is only expressible in Cloudinary's URL grammar; tint only in
        imgix's <code style="font-family:ui-monospace,monospace;">monochrome=</code>.
        Other URLs drop them silently.
      </p>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">
          Vignette ({float_label(@vignette.strength)})
        </span>
        <input
          type="range"
          name="vignette"
          min="0"
          max="1"
          step="0.05"
          value={@vignette.strength}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:flex;align-items:center;gap:8px;">
        <span class="ip-text-dim" style="font-size:11px;flex:1;">Tint colour</span>
        <input
          type="color"
          name="tint"
          value={tint_hex(@tint)}
          phx-debounce="400"
          style="background:transparent;border:1px solid var(--ip-border);border-radius:4px;height:24px;width:48px;padding:0;cursor:pointer;"
        />
      </label>

      <p
        class="ip-section-title"
        style="margin:8px 0 0 0;padding-top:12px;border-top:1px solid var(--ip-border);"
      >
        Adjust
      </p>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">
          Brightness ({float_label(@adjust.brightness)})
        </span>
        <input
          type="range"
          name="brightness"
          min="0"
          max="2"
          step="0.05"
          value={@adjust.brightness}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">
          Contrast ({float_label(@adjust.contrast)})
        </span>
        <input
          type="range"
          name="contrast"
          min="0"
          max="2"
          step="0.05"
          value={@adjust.contrast}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">
          Saturation ({float_label(@adjust.saturation)})
        </span>
        <input
          type="range"
          name="saturation"
          min="0"
          max="2"
          step="0.05"
          value={@adjust.saturation}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>

      <label style="display:block;">
        <span class="ip-text-dim" style="font-size:11px;">Gamma ({float_label(@adjust.gamma)})</span>
        <input
          type="range"
          name="gamma"
          min="0.1"
          max="3"
          step="0.05"
          value={@adjust.gamma}
          style="margin-top:8px;"
          phx-debounce="400"
        />
      </label>
    </form>
    """
  end

  defp float_label(nil) do
    "—"
  end

  defp float_label(number) when is_number(number) do
    :erlang.float_to_binary(number * 1.0, decimals: 2)
  end

  # The `<input type="color">` element wants a #rrggbb string.
  # Tint can hold either a hex string (from a previous color
  # event) or an [r, g, b] list (when set programmatically).
  defp tint_hex(%Operations.Tint{color: "#" <> _ = hex}) do
    hex
  end

  defp tint_hex(%Operations.Tint{color: [_red, _green, _blue] = rgb}) do
    "#" <> Enum.map_join(rgb, "", &hex_pair/1)
  end

  defp tint_hex(_) do
    "#000000"
  end

  defp hex_pair(channel) do
    channel
    |> Integer.to_string(16)
    |> String.pad_leading(2, "0")
  end

  # Build a filename for the Download button. Tags the original
  # stem with the provider (so a user comparing all four CDNs
  # ends up with `cat-cloudflare.webp`, `cat-imgix.webp`, …) and
  # uses the requested format extension when set, otherwise the
  # original.
  defp download_filename(provider, source_filename, image_attrs, jxl_encodes?) do
    stem = Path.rootname(source_filename)

    ext =
      format_ext(image_attrs[:format], provider, jxl_encodes?) || Path.extname(source_filename)

    "#{stem}-#{provider}#{ext}"
  end

  # JPEG XL is written only by the CDNs whose URL names it, and only
  # where this libvips has libjxl; image_plug serves WebP otherwise.
  # IIIF writes `jpg`, and the other CDNs leave the format out.
  defp format_ext(:jxl, provider, true) when provider in @jxl_providers do
    ".jxl"
  end

  defp format_ext(:jxl, provider, false) when provider in @jxl_providers do
    ".webp"
  end

  defp format_ext(:jxl, :iiif, _jxl_encodes?) do
    ".jpg"
  end

  defp format_ext(:jxl, _provider, _jxl_encodes?) do
    nil
  end

  defp format_ext(format, _provider, _jxl_encodes?) do
    format_ext(format)
  end

  defp format_ext(:jpeg) do
    ".jpg"
  end

  defp format_ext(:png) do
    ".png"
  end

  defp format_ext(:webp) do
    ".webp"
  end

  defp format_ext(:avif) do
    ".avif"
  end

  defp format_ext(_) do
    nil
  end

  defp format_option_label(:jxl, false) do
    "jxl (served as WebP here)"
  end

  defp format_option_label(format, _jxl_encodes?) do
    Atom.to_string(format)
  end

  defp jxl_format_note(true) do
    "Only the Cloudinary (f_jxl) and imgix (fm=jxl) URLs name JPEG XL; the other CDNs leave the format out and IIIF writes jpg. Safari shows JPEG XL; Chrome and Firefox do not."
  end

  defp jxl_format_note(false) do
    "Only the Cloudinary (f_jxl) and imgix (fm=jxl) URLs name JPEG XL. This server's libvips has no libjxl, so image_plug serves those as WebP, marked with an x-image-plug-format-fallback: jxl->webp header."
  end

  defp accepted_extensions(jxl_decodes?) do
    if jxl_decodes? do
      @accept ++ [".jxl"]
    else
      @accept
    end
  end

  defp accepted_formats_text(jxl_decodes?) do
    if jxl_decodes? do
      "JPEG, PNG, GIF, WebP, AVIF, JPEG XL"
    else
      "JPEG, PNG, GIF, WebP, AVIF"
    end
  end

  defp render_render_mode_card(assigns) do
    assigns = assign(assigns, :picture_format_options, @picture_formats)

    ~H"""
    <div class="ip-card" style="display:flex;flex-direction:column;gap:12px;">
      <p class="ip-section-title" style="margin:0;">Render mode</p>

      <div style="display:flex;gap:8px;">
        <button
          type="button"
          phx-click="set_render_mode"
          phx-value-mode="image"
          class={["ip-button", @render_mode == :image && "active"]}
          style={@render_mode == :image && "border-color:var(--ip-accent);"}
        >
          &lt;.image&gt;
        </button>
        <button
          type="button"
          phx-click="set_render_mode"
          phx-value-mode="picture"
          class={["ip-button", @render_mode == :picture && "active"]}
          style={@render_mode == :picture && "border-color:var(--ip-accent);"}
        >
          &lt;.picture&gt;
        </button>
      </div>

      <%= if @render_mode == :picture do %>
        <p class="ip-section-title" style="margin:8px 0 0 0;">Picture sources</p>
        <p class="ip-text-faint" style="margin:0;font-size:11px;">
          Each format becomes a
          <code style="font-family:ui-monospace,monospace;">&lt;source srcset&gt;</code>
          row; JPEG XL gets one only on Cloudinary and imgix.
          The fallback <code style="font-family:ui-monospace,monospace;">&lt;img&gt;</code>
          uses the Format select if set, otherwise the original.
        </p>
        <div style="display:flex;flex-wrap:wrap;gap:6px;">
          <button
            :for={fmt <- @picture_format_options}
            type="button"
            phx-click="toggle_picture_format"
            phx-value-format={Atom.to_string(fmt)}
            class="ip-button"
            style={
              fmt in @picture_formats &&
                "border-color:var(--ip-accent);background:color-mix(in srgb, var(--ip-accent) 10%, var(--ip-surface-2));"
            }
          >
            {fmt}
          </button>
        </div>
      <% end %>
    </div>
    """
  end

  defp render_source_card(assigns) do
    ~H"""
    <div class="ip-card">
      <p class="ip-section-title" style="margin:0 0 8px 0;">Source</p>
      <p style="margin:0;font-family:ui-monospace,monospace;font-size:12px;word-break:break-all;">
        {@source.filename}
      </p>
      <p class="ip-text-faint" style="margin:4px 0 0 0;font-size:11px;">
        {format_bytes(@source.size)}
      </p>
      <button
        type="button"
        phx-click="clear_source"
        class="ip-text-dim"
        style="margin-top:16px;background:transparent;border:0;padding:0;font-size:12px;text-decoration:underline;cursor:pointer;"
      >
        Drop a different image
      </button>
    </div>
    """
  end

  # ---- HEEx snippet generation ------------------------------------
  #
  # The snippet is a faithful serialization of the same
  # `Image.Components.image/1` call that renders the live
  # transformed preview. The two share `pipeline_to_image_attrs/1`
  # so they cannot drift.

  defp heex_snippet(:image, image_attrs, source_path, provider, _formats) do
    snippet_for("Image.Components.image", image_attrs, source_path, provider, [])
  end

  defp heex_snippet(:picture, image_attrs, source_path, provider, formats) do
    extra =
      case formats do
        [] -> []
        list -> [{:formats, list}]
      end

    snippet_for("Image.Components.picture", image_attrs, source_path, provider, extra)
  end

  defp snippet_for(component, image_attrs, source_path, provider, extras) do
    host = provider_host(provider)

    host_line =
      if host == "" do
        ""
      else
        ~s(  host="#{host}"\n)
      end

    attrs_text =
      Enum.map_join(image_attrs ++ extras, "\n", fn {k, v} -> ~s(  #{k}=#{format_attr(v)}) end)

    """
    <#{component}
      src=\"#{source_path}\"
      provider={:#{provider}}
    #{host_line}#{attrs_text}
    />
    """
  end

  # Map provider atom → mount-path host. Mirrors the four
  # `forward` declarations in `router.ex`. The Cloudflare URL
  # projector adds `/cdn-cgi/image/...` after the host; the
  # other three projectors add their own per-provider segments
  # after the host.
  defp provider_host(:cloudflare) do
    "/img"
  end

  defp provider_host(:cloudinary) do
    "/cloudinary"
  end

  defp provider_host(:imgix) do
    "/imgix"
  end

  defp provider_host(:imagekit) do
    "/imagekit"
  end

  # IIIF — the projector default `iiif_prefix` is `/iiif/3` and the
  # router forwards the IIIF provider at `/iiif/3` with
  # `endpoint: ""`, so we leave `host` empty and let the projector
  # add the prefix.
  defp provider_host(:iiif) do
    ""
  end

  defp pipeline_to_image_attrs(pipeline) do
    resize =
      Enum.find(pipeline.operations, fn operation -> operation.__struct__ == Operations.Resize end)

    adjust =
      Enum.find(pipeline.operations, fn operation -> operation.__struct__ == Operations.Adjust end)

    blur =
      Enum.find(pipeline.operations, fn operation -> operation.__struct__ == Operations.Blur end)

    sharpen =
      Enum.find(pipeline.operations, fn operation ->
        operation.__struct__ == Operations.Sharpen
      end)

    vignette =
      Enum.find(pipeline.operations, fn operation ->
        operation.__struct__ == Operations.Vignette
      end)

    tint =
      Enum.find(pipeline.operations, fn operation -> operation.__struct__ == Operations.Tint end)

    background =
      Enum.find(pipeline.operations, fn operation ->
        operation.__struct__ == Operations.Background
      end)

    output = pipeline.output

    []
    |> attr_if(resize, :width, &Map.get(&1, :width))
    |> attr_if(resize, :height, &Map.get(&1, :height))
    |> attr_if(resize, :fit, &reject_default(Map.get(&1, :fit), :contain))
    |> attr_if(resize, :gravity, &reject_default(Map.get(&1, :gravity), :center))
    |> attr_if(resize, :dpr, &reject_default(Map.get(&1, :dpr), 1))
    |> attr_if(resize, :face_zoom, &reject_default(Map.get(&1, :face_zoom), 0.0))
    |> attr_if(output, :format, &reject_default(Map.get(&1, :type), :auto))
    |> attr_if(output, :quality, &Map.get(&1, :quality))
    |> attr_if(blur, :blur, &reject_default(Map.get(&1, :sigma), 0.0))
    |> attr_if(sharpen, :sharpen, &reject_default(Map.get(&1, :sigma), 0.0))
    |> attr_if(adjust, :brightness, &reject_default(Map.get(&1, :brightness), 1.0))
    |> attr_if(adjust, :contrast, &reject_default(Map.get(&1, :contrast), 1.0))
    |> attr_if(adjust, :saturation, &reject_default(Map.get(&1, :saturation), 1.0))
    |> attr_if(adjust, :gamma, &reject_default(Map.get(&1, :gamma), 1.0))
    |> attr_if(vignette, :vignette, &reject_default(Map.get(&1, :strength), 0.0))
    |> attr_if(tint, :tint, &Map.get(&1, :color))
    |> attr_if(background, :background, &Map.get(&1, :color))
  end

  defp attr_if(acc, nil, _key, _fun) do
    acc
  end

  defp attr_if(acc, struct, key, fun) do
    value = fun.(struct)

    if is_nil(value) do
      acc
    else
      acc ++ [{key, value}]
    end
  end

  defp reject_default(value, default) when value == default do
    nil
  end

  defp reject_default(value, _default) do
    value
  end

  defp format_attr(value) when is_binary(value) do
    ~s("#{value}")
  end

  defp format_attr(value) when is_atom(value) do
    "{:#{value}}"
  end

  defp format_attr(value) when is_integer(value) do
    "{#{value}}"
  end

  defp format_attr(value) when is_float(value) do
    "{#{:erlang.float_to_binary(value, decimals: 2)}}"
  end

  defp format_attr(list) when is_list(list) do
    body = Enum.map_join(list, ", ", &format_atom_or_value/1)
    "{[#{body}]}"
  end

  defp format_attr(value) do
    "{#{inspect(value)}}"
  end

  defp format_atom_or_value(value) when is_atom(value) do
    ":#{value}"
  end

  defp format_atom_or_value(value) do
    inspect(value)
  end

  defp render_code_panel(assigns) do
    ~H"""
    <div class="ip-card-lg">
      <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:16px;gap:12px;">
        <h2 class="ip-section-title" style="margin:0;">HEEx</h2>
        <div style="display:flex;align-items:center;gap:12px;">
          <p class="ip-text-dim" style="margin:0;font-size:11px;">
            Drop straight into a Phoenix template — needs
            <code style="font-family:ui-monospace,monospace;">image_components</code> in deps.
          </p>
          <button
            type="button"
            class="ip-button"
            phx-hook="CopyToClipboard"
            id="copy-heex-snippet"
            data-copy-text={@heex_snippet}
            style="font-size:11px;padding:4px 10px;"
          >
            Copy
          </button>
        </div>
      </div>
      <pre class="ip-code"><code>{@heex_snippet}</code></pre>
    </div>
    """
  end

  defp render_url_panel(assigns) do
    ~H"""
    <div class="ip-card-lg">
      <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:16px;gap:12px;">
        <h2 class="ip-section-title" style="margin:0;">URLs</h2>
        <p class="ip-text-dim" style="margin:0;font-size:11px;">
          Click a row to use it as the live preview source.
        </p>
      </div>

      <ul style="list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:8px;">
        <li :for={{id, label, url} <- @cdn_urls} style="margin:0;position:relative;">
          <button
            type="button"
            phx-click="select_cdn"
            phx-value-cdn={id}
            class={["ip-url-row", @selected_cdn == id && "active"]}
          >
            <div style="display:flex;align-items:baseline;justify-content:space-between;gap:12px;">
              <span class="ip-section-title">{label}</span>
              <span class="ip-text-faint" style="font-size:10px;">{byte_size(url)} B</span>
            </div>
            <p style="margin:4px 0 0 0;padding-right:60px;font-size:11px;font-family:ui-monospace,monospace;word-break:break-all;">
              {url}
            </p>
            <%!-- The operations `Image.Components.URL.iiif/2` documents as dropped. --%>
            <p
              :if={id == :iiif}
              id="iiif-dropped-note"
              class="ip-text-faint"
              style="margin:6px 0 0 0;font-size:10px;"
            >
              IIIF's URL grammar has no cover crop, gravity, face zoom, numeric quality or effects (blur, sharpen, vignette, tint, background, colour adjustments other than grayscale), so this URL leaves them out.
            </p>
          </button>
          <button
            type="button"
            class="ip-button"
            phx-hook="CopyToClipboard"
            id={"copy-#{id}"}
            data-copy-text={url}
            style="position:absolute;top:10px;right:10px;font-size:10px;padding:3px 8px;"
          >
            Copy
          </button>
        </li>
      </ul>
    </div>
    """
  end

  defp render_preview(assigns) do
    # The transformed `<img>` is rendered by `Image.Components.image/1`
    # — the same component the snippet panel below shows. The
    # attribute set is computed once in render_workbench and
    # passed in via `@image_attrs`.
    ~H"""
    <div class="ip-card-lg">
      <h2 class="ip-section-title" style="margin:0 0 16px 0;">Preview</h2>
      <div style="display:grid;grid-template-columns:1fr 1fr;gap:24px;">
        <div>
          <p class="ip-text-dim" style="margin:0 0 8px 0;font-size:11px;">Original</p>
          <img src={@source.url} style="border-radius:8px;width:100%;display:block;" />
        </div>
        <div>
          <div style="display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:8px;">
            <p class="ip-text-dim" style="margin:0;font-size:11px;">
              Transformed <span class="ip-text-faint">({@render_mode})</span>
            </p>
            <a
              href={@preview_url}
              download={
                download_filename(@selected_cdn, @source.filename, @image_attrs, @jxl_encodes?)
              }
              class="ip-button"
              style="font-size:10px;padding:3px 8px;text-decoration:none;display:inline-flex;align-items:center;gap:4px;"
              title="Download the transformed image"
            >
              <span>↓</span> Download
            </a>
          </div>
          <%= if @render_mode == :picture do %>
            <.picture
              src={@source.path}
              provider={@selected_cdn}
              host={@provider_host}
              formats={@picture_formats}
              style="border-radius:8px;width:100%;display:block;"
              {@image_attrs}
            />
          <% else %>
            <.image
              src={@source.path}
              provider={@selected_cdn}
              host={@provider_host}
              style="border-radius:8px;width:100%;display:block;"
              {@image_attrs}
            />
          <% end %>
        </div>
      </div>
      <p
        class="ip-text-dim"
        style="margin:16px 0 0 0;font-size:11px;font-family:ui-monospace,monospace;word-break:break-all;"
      >
        {@preview_url}
      </p>
    </div>
    """
  end

  defp error_to_string(:not_accepted, jxl_decodes?) do
    "Only #{accepted_formats_text(jxl_decodes?)}"
  end

  defp error_to_string(other, _jxl_decodes?) do
    error_to_string(other)
  end

  defp error_to_string(:too_large) do
    "File is larger than 10 MB"
  end

  defp error_to_string(:too_many_files) do
    "Drop one image at a time"
  end

  defp error_to_string(other) do
    to_string(other)
  end

  defp format_bytes(bytes) when bytes < 1024 do
    "#{bytes} B"
  end

  defp format_bytes(bytes) when bytes < 1_048_576 do
    "#{Float.round(bytes / 1024, 1)} KB"
  end

  defp format_bytes(bytes) do
    "#{Float.round(bytes / 1_048_576, 1)} MB"
  end
end
