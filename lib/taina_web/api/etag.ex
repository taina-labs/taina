defmodule TainaWeb.API.Etag do
  @moduledoc """
  Requisicoes condicionais nas colecoes: ETag fraca sobre o conjunto inteiro
  (nao sobre a pagina) e `304` sem corpo quando o `If-None-Match` do cliente
  ainda bate.
  """

  import Plug.Conn

  alias Taina.Ybira.Etag
  alias Ypy.Scope

  @type conn :: Plug.Conn.t()
  @type count :: non_neg_integer()
  @type etag :: String.t()
  @type rkey :: String.t()
  @type scope :: Scope.t()
  @type timestamp :: DateTime.t()

  @doc "O ETag de arquivos e subpastas que entram no conteudo de uma pasta."
  @spec folder_files(scope(), nil | rkey()) :: {:ok, etag()} | {:error, :not_found | :forbidden}
  defdelegate folder_files(scope, folder_rkey), to: Etag

  @doc """
  O ETag bate com o `If-None-Match` do cliente? Bate: `{:not_modified, conn}`
  com o `304` sem corpo (o ETag segue na resposta, para o cliente conferir).
  Nao bate: `{:fresh, conn}` com o ETag anotado, e a listagem segue.
  """
  @spec handle(conn(), etag()) :: {:not_modified, conn()} | {:fresh, conn()}
  def handle(conn, etag) when is_binary(etag) do
    conn = put_resp_header(conn, "etag", etag)

    if matches?(if_none_match(conn), etag) do
      {:not_modified, send_resp(conn, 304, "")}
    else
      {:fresh, conn}
    end
  end

  @doc "O ETag da colecao legivel de fotos e videos."
  @spec photos(scope()) :: {:ok, etag()} | {:error, term()}
  defdelegate photos(scope), to: Etag

  @doc "O ETag de todo o conjunto legivel."
  @spec readable_files(scope()) :: {:ok, etag()} | {:error, term()}
  defdelegate readable_files(scope), to: Etag

  @doc "O ETag da colecao de espelho do proprietario, incluindo arquivos na lixeira."
  @spec mirror_files(scope()) :: {:ok, etag()} | {:error, term()}
  defdelegate mirror_files(scope), to: Etag

  @doc "O token do ETag: a contagem e o maior `updated_at` em unix (0 quando vazio)."
  @spec token(count(), nil | timestamp()) :: etag()
  defdelegate token(count, timestamp), to: Etag

  @doc "O ETag do lixo da propria pessoa."
  @spec trash(scope()) :: {:ok, etag()} | {:error, term()}
  defdelegate trash(scope), to: Etag

  defp if_none_match(conn) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&String.trim/1)
  end

  # O header pode vir repetido e com varios ETags num valor so. `*` casa com
  # qualquer representacao existente (RFC 9110, secao 13.1.2) e a comparacao
  # e fraca: um proxy pode ecoar o token sem o `W/` da frente.
  defp matches?(tokens, etag) do
    "*" in tokens or Enum.any?(tokens, &(String.trim_leading(&1, "W/") == String.trim_leading(etag, "W/")))
  end
end
