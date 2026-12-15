defmodule TainaWeb.UploadController do
  use TainaWeb, :controller

  import TainaWeb.Auth, only: [require_authenticated_json: 2]

  alias Taina.Ybira.Uploads
  alias Ypy.Scope

  require Logger

  plug :require_authenticated_json

  def create(conn, params) do
    case conn.assigns[:current_scope] do
      %Scope{} = scope ->
        create_upload(conn, scope, params)

      _missing_scope ->
        reply_error(
          conn,
          401,
          "not_authenticated",
          "Sessão encerrada. Entre novamente para enviar arquivos.",
          "Requisicao sem sessao autenticada."
        )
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
    {status, code, message, detail} = error_response(reason)
    reply_error(conn, status, code, message, detail)
  end

  defp reply_error(conn, status, code, message, detail) do
    body = %{code: code, message: message, detail: detail}

    body =
      case request_id(conn) do
        request_id when is_binary(request_id) -> Map.put(body, :request_id, request_id)
        _missing -> body
      end

    conn
    |> put_status(status)
    |> json(body)
  end

  defp request_id(conn) do
    case Keyword.get(Logger.metadata(), :request_id) do
      request_id when is_binary(request_id) ->
        request_id

      _missing ->
        conn
        |> Plug.Conn.get_resp_header("x-request-id")
        |> List.first()
    end
  end

  @doc false
  def error_response(:storage_quota_exceeded) do
    {413, "storage_quota_exceeded", "Espaço da comunidade cheio. Libere espaço em Armazenamento.",
     "Limite de armazenamento da comunidade atingido."}
  end

  def error_response(:blob_too_large) do
    {413, "blob_too_large", "Este arquivo passou do tamanho máximo permitido.",
     "Arquivo maior que o limite configurado por arquivo."}
  end

  def error_response(:empty_file) do
    {422, "empty_file", "O arquivo está vazio.", "Tamanho recebido igual a 0 bytes."}
  end

  def error_response(:missing_file) do
    {422, "missing_file", "Escolha um arquivo para enviar.", "Campo file ausente na requisicao multipart."}
  end

  def error_response(:invalid_filename) do
    {422, "invalid_filename", "Nome de arquivo inválido.", "Nome do arquivo rejeitado na validacao."}
  end

  def error_response(:invalid_relative_path) do
    {422, "invalid_relative_path", "Caminho de pasta inválido.", "Caminho relativo rejeitado na validacao."}
  end

  def error_response(reason) when reason in [:invalid_size, :size_mismatch] do
    {422, "invalid_size", "Não foi possível conferir o tamanho do arquivo.",
     "Tamanho informado nao bate com o arquivo recebido."}
  end

  def error_response(:owner_inactive) do
    {403, "owner_inactive", "Sua conta não está ativa.", "Conta desativada no momento do envio."}
  end

  def error_response(:database_error) do
    {503, "database_busy", "O servidor estava ocupado ao registrar o envio. Tente novamente.",
     "Banco ocupado ou indisponivel durante o registro (database_error)."}
  end

  def error_response(:enqueue_failed) do
    {503, "enqueue_failed", "O arquivo chegou, mas nao foi possivel colocar na fila agora. Tente novamente.",
     "Falha ao enfileirar o processamento no servidor (enqueue_failed)."}
  end

  def error_response(:staging_failed) do
    {500, "staging_failed", "Nao foi possivel salvar o arquivo temporariamente no servidor. Tente novamente.",
     "Falha de gravacao na area temporaria do disco (staging_failed)."}
  end

  def error_response(reason) do
    {500, "upload_failed", "Não foi possível receber este arquivo agora. Tente novamente.",
     "Erro interno ao receber o arquivo (#{inspect_reason(reason)})."}
  end

  defp inspect_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp inspect_reason(_reason), do: "unexpected"
end
