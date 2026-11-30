defmodule TainaWeb.UploadController do
  use TainaWeb, :controller

  import TainaWeb.Auth, only: [require_authenticated_json: 2]

  alias Taina.Ybira.Uploads
  alias Ypy.Scope

  plug :require_authenticated_json

  def create(conn, params) do
    case conn.assigns[:current_scope] do
      %Scope{} = scope ->
        create_upload(conn, scope, params)

      _missing_scope ->
        reply_error(conn, 401, "not_authenticated", "Sessão encerrada. Entre novamente para enviar arquivos.")
    end
  end

  defp create_upload(conn, scope, params) do
    with {:ok, upload} <- extract_upload(params),
         {:ok, %{size: size}} <- File.stat(upload.path),
         :ok <- validate_nonempty(size),
         attrs = build_attrs(upload, size, params),
         {:ok, staged} <- Uploads.stage_and_enqueue(scope, upload.path, attrs) do
      conn
      |> put_status(202)
      |> json(%{
        upload: %{
          public_id: staged.public_id,
          filename: staged.filename,
          state: Atom.to_string(staged.state)
        }
      })
    else
      {:error, reason} ->
        reply_upload_error(conn, reason)
    end
  end

  defp extract_upload(%{"file" => %Plug.Upload{} = upload}), do: {:ok, upload}
  defp extract_upload(_params), do: {:error, :missing_file}

  defp validate_nonempty(0), do: {:error, :empty_file}
  defp validate_nonempty(size) when is_integer(size) and size > 0, do: :ok
  defp validate_nonempty(_size), do: {:error, :invalid_size}

  defp build_attrs(%Plug.Upload{filename: filename}, size, params) do
    Map.merge(%{filename: filename, size: size}, optional_attrs(params))
  end

  defp optional_attrs(params) do
    Enum.reduce(
      [{"folder_rkey", :folder_rkey}, {"relative_path", :relative_path}],
      %{},
      fn {param, key}, attrs ->
        case optional_param(params, param) do
          nil -> attrs
          value -> Map.put(attrs, key, value)
        end
      end
    )
  end

  defp optional_param(params, key) do
    case Map.get(params, key) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end

      _other ->
        nil
    end
  end

  defp reply_upload_error(conn, reason) do
    {status, code, message} = error_response(reason)
    reply_error(conn, status, code, message)
  end

  defp reply_error(conn, status, code, message) do
    conn
    |> put_status(status)
    |> json(%{code: code, message: message})
  end

  defp error_response(:storage_quota_exceeded) do
    {413, "storage_quota_exceeded", "Espaço da comunidade cheio. Libere espaço em Armazenamento."}
  end

  defp error_response(:blob_too_large), do: {413, "blob_too_large", "Este arquivo passou do tamanho máximo permitido."}

  defp error_response(:empty_file), do: {422, "empty_file", "O arquivo está vazio."}

  defp error_response(:missing_file), do: {422, "missing_file", "Escolha um arquivo para enviar."}

  defp error_response(:invalid_filename), do: {422, "invalid_filename", "Nome de arquivo inválido."}

  defp error_response(:invalid_relative_path), do: {422, "invalid_relative_path", "Caminho de pasta inválido."}

  defp error_response(reason) when reason in [:invalid_size, :size_mismatch],
    do: {422, "invalid_size", "Não foi possível conferir o tamanho do arquivo."}

  defp error_response(:owner_inactive), do: {403, "owner_inactive", "Sua conta não está ativa."}

  defp error_response(_reason),
    do: {500, "upload_failed", "Não foi possível receber este arquivo agora. Tente novamente."}
end
