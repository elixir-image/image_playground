defmodule ImagePlayground.ApplicationTest do
  use ExUnit.Case, async: true

  @svg ~s(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>)

  describe "start/2" do
    test "blocks libvips' untrusted loaders" do
      assert {:error, _reason} = Image.from_svg(@svg)
    end

    test "leaves the trusted loaders working" do
      {:ok, image} = Image.new(10, 10, color: :red)
      {:ok, png} = Image.write(image, :memory, suffix: ".png")

      assert {:ok, decoded} = Image.from_binary(png)
      assert Image.width(decoded) == 10
    end
  end
end
