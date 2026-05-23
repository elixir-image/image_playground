defmodule ImagePlaygroundWeb.PageControllerTest do
  use ImagePlaygroundWeb.ConnCase

  test "GET / renders the Image Playground", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Image Playground"
  end
end
