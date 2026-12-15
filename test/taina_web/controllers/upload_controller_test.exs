defmodule TainaWeb.UploadControllerTest do
  # This test changes the application-wide storage_root setting, so it cannot run async.
  use TainaWeb.ConnCase, async: false

  import Taina.Fixtures

  alias Taina.Repo
  alias Taina.Scope
  alias Taina.Ybira.Uploads
  alias TainaWeb.UploadController

  setup do
    root = Path.join(System.tmp_dir!(), "taina_upload_controller_test_#{Ecto.UUID.generate()}")
    previous_storage_root = Application.get_env(:taina, :storage_root)
    Application.put_env(:taina, :storage_root, Path.join(root, "storage"))

    on_exit(fn ->
      Application.put_env(:taina, :storage_root, previous_storage_root)
      File.rm_rf!(root)
    end)

    tekoa = tekoa_fixture()
    ava = active_ava_fixture(tekoa)

    %{
      source_root: Path.join(root, "source"),
      tekoa: tekoa,
      ava: ava,
      scope: Scope.new(ava, tekoa)
    }
  end

  test "returns 401 without a session", %{conn: conn} do
    conn = post(conn, ~p"/uploads", %{})

    assert %{"code" => "not_authenticated"} = json_response(conn, 401)
  end

  test "accepts a multipart upload and lists the durable upload", ctx do
    upload = multipart_upload(ctx, "community notes", "notes.txt")

    conn = ctx.conn |> log_in(ctx.ava) |> post(~p"/uploads", %{"file" => upload})

    assert %{
             "upload" => %{
               "public_id" => public_id,
               "filename" => "notes.txt",
               "state" => "queued"
             }
           } = json_response(conn, 202)

    assert {:ok, [created]} = Uploads.list(ctx.scope)
    assert created.public_id == public_id
    assert created.filename == "notes.txt"
  end

  test "persists the trimmed folder key and relative path", ctx do
    upload = multipart_upload(ctx, "photo bytes", "photo.jpg")

    conn =
      ctx.conn
      |> log_in(ctx.ava)
      |> post(~p"/uploads", %{
        "file" => upload,
        "folder_rkey" => " folder-key ",
        "relative_path" => " Photos/2026/photo.jpg "
      })

    assert %{"upload" => %{"public_id" => public_id}} = json_response(conn, 202)
    assert {:ok, [created]} = Uploads.list(ctx.scope)
    assert created.public_id == public_id
    assert created.folder_rkey == "folder-key"
    assert created.relative_path == "Photos/2026/photo.jpg"
  end

  test "returns 422 when the file is missing", %{conn: conn, ava: ava} do
    conn = conn |> log_in(ava) |> post(~p"/uploads", %{})

    assert %{
             "code" => "missing_file",
             "message" => "Escolha um arquivo para enviar.",
             "detail" => "Campo file ausente na requisicao multipart."
           } = json_response(conn, 422)
  end

  test "returns 422 for an empty file", ctx do
    upload = multipart_upload(ctx, "", "empty.txt")
    conn = ctx.conn |> log_in(ctx.ava) |> post(~p"/uploads", %{"file" => upload})

    assert %{"code" => "empty_file"} = json_response(conn, 422)
  end

  test "returns 413 when the community storage quota is exceeded", ctx do
    assert {:ok, _tekoa} =
             ctx.tekoa
             |> Ecto.Changeset.change(storage_quota_bytes: 1, storage_used_bytes: 0)
             |> Repo.update()

    upload = multipart_upload(ctx, "more than one byte", "large.txt")
    conn = ctx.conn |> log_in(ctx.ava) |> post(~p"/uploads", %{"file" => upload})

    assert %{
             "code" => "storage_quota_exceeded",
             "detail" => "Limite de armazenamento da comunidade atingido."
           } = json_response(conn, 413)
  end

  test "includes the request id from the request header", %{conn: conn, ava: ava} do
    request_id = "req-upload-controller-123"

    conn =
      conn
      |> put_req_header("x-request-id", request_id)
      |> log_in(ava)
      |> post(~p"/uploads", %{})

    assert %{"code" => "missing_file", "request_id" => ^request_id} =
             json_response(conn, 422)

    assert get_resp_header(conn, "x-request-id") == [request_id]
  end

  test "maps concrete server errors to honest statuses, codes and diagnostics" do
    assert {503, "database_busy", message, detail} =
             UploadController.error_response(:database_error)

    assert message == "O servidor estava ocupado ao registrar o envio. Tente novamente."
    assert detail =~ "database_error"

    assert {503, "enqueue_failed", message, detail} =
             UploadController.error_response(:enqueue_failed)

    assert message =~ "nao foi possivel colocar na fila"
    assert detail =~ "enqueue_failed"

    assert {500, "staging_failed", message, detail} =
             UploadController.error_response(:staging_failed)

    assert message =~ "salvar o arquivo temporariamente"
    assert detail =~ "staging_failed"
  end

  test "fallback diagnostics expose only safe atom names" do
    assert {500, "upload_failed", _, "Erro interno ao receber o arquivo (unexpected_persist)."} =
             UploadController.error_response(:unexpected_persist)

    assert {500, "upload_failed", _, "Erro interno ao receber o arquivo (unexpected)."} =
             UploadController.error_response(%{path: "/tmp/private", stacktrace: "secret"})
  end

  defp multipart_upload(ctx, contents, filename) do
    File.mkdir_p!(ctx.source_root)
    source_filename = safe_fixture_filename("source-upload")
    root = Path.expand(ctx.source_root)
    target = Path.expand(source_filename, root)
    assert Path.dirname(target) == root
    File.write!(target, contents)

    %Plug.Upload{
      path: target,
      filename: filename,
      content_type: "application/octet-stream"
    }
  end

  defp safe_fixture_filename(name) do
    if is_binary(name) and String.valid?(name) and Path.basename(name) == name and
         name not in ["", ".", ".."] and not String.contains?(name, ["\\", <<0>>]) do
      name
    else
      raise ArgumentError, "invalid fixture filename"
    end
  end
end
