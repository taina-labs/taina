# Static behavior is exercised through the endpoint plug pipeline, not a
# dedicated lib module.
# credo:disable-for-next-line OptimumCredo.Check.Readability.TestPathMismatch
defmodule TainaWeb.StaticManifestTest do
  use TainaWeb.ConnCase, async: true

  test "serves digested manifest paths" do
    name = "manifest-#{Ecto.UUID.generate()}.webmanifest"
    path = static_path(name)
    manifest = ~S|{"name": "Tainá"}|

    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    File.write!(path, manifest)
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    on_exit(fn -> File.rm(path) end)

    conn = get(build_conn(), "/" <> name)

    assert conn.status == 200
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/manifest+json"
    assert response(conn, 200) == manifest
  end

  test "serves digested favicon paths" do
    name = "favicon-#{Ecto.UUID.generate()}.ico"
    path = static_path(name)

    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    File.write!(path, "icon")
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    on_exit(fn -> File.rm(path) end)

    conn = get(build_conn(), "/" <> name)

    assert conn.status == 200
    assert response(conn, 200) == "icon"
  end

  # The test writes a short-lived fixture beside the real static files so
  # Plug.Static resolves it exactly as it would a `phx.digest` output.
  defp static_path(name) do
    Path.join([to_string(:code.priv_dir(:taina)), "static", name])
  end
end
