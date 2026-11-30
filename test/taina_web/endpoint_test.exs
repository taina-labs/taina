defmodule TainaWeb.EndpointTest do
  use TainaWeb.ConnCase, async: true

  test "serves the web app manifest and its icons", %{conn: conn} do
    conn = get(conn, "/manifest.webmanifest")

    assert conn.status == 200
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/manifest+json"

    manifest = conn |> response(200) |> JSON.decode!()

    assert manifest["name"] == "Tainá"
    assert manifest["display"] == "standalone"

    static_dir = Path.join(:code.priv_dir(:taina), "static")

    Enum.each(manifest["icons"], fn icon ->
      icon_path = Path.join(static_dir, String.trim_leading(icon["src"], "/"))
      assert File.exists?(icon_path)

      icon_conn = get(build_conn(), icon["src"])
      assert icon_conn.status == 200
    end)
  end
end
