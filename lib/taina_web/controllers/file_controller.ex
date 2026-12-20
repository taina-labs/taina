defmodule TainaWeb.FileController do
  @moduledoc """
  Download e miniatura de arquivos do Ybira na web.

  Autenticacao por sessao (cookie do Phoenix): a pipeline `:authenticated` faz
  `fetch_session` e `Maraca.get_session_user/1` resolve o Ava + a Tekoa, de onde
  montamos o `Scope`. Os bytes saem pelo `TainaWeb.FileServing`, o mesmo da API;
  aqui so ficam a auth por sessao e o redirect das telas.
  """

  use TainaWeb, :controller

  alias Taina.Maraca
  alias Taina.Scope
  alias Taina.Ybira
  alias TainaWeb.FileServing
  alias TainaWeb.ZipStream

  def download(conn, %{"rkey" => rkey}) do
    with {:ok, ava} <- Maraca.get_session_user(conn),
         scope = Scope.for_ava(ava),
         {:ok, file} <- Ybira.get_file(scope, rkey),
         {:ok, path} <- Ybira.blob_path(file) do
      FileServing.serve(conn, file, path)
    else
      # Casa de outra pessoa: o navegador recebe uma pagina, nao um 403 vazio.
      # A tela do arquivo e que mostra o porque e o caminho (Pedir acesso).
      {:error, :forbidden} -> redirect(conn, to: ~p"/documentos/#{rkey}")
      {:error, :not_authenticated} -> redirect(conn, to: ~p"/login")
      {:error, :not_found} -> send_resp(conn, 404, "")
    end
  end

  def thumbnail(conn, %{"rkey" => rkey, "size" => size}) do
    with {:ok, ava} <- Maraca.get_session_user(conn),
         scope = Scope.for_ava(ava),
         {:ok, file} <- Ybira.get_file(scope, rkey),
         {:ok, metadata} <- Ybira.photo_metadata(scope, file) do
      FileServing.thumbnail(conn, metadata, size)
    else
      # Mesma regra do download: sem pagina em branco; quem nao pode ler o
      # arquivo e levado a tela dele (Pedir acesso).
      {:error, :forbidden} -> redirect(conn, to: ~p"/documentos/#{rkey}")
      {:error, :not_authenticated} -> redirect(conn, to: ~p"/login")
      _ -> send_resp(conn, 404, "")
    end
  end

  def trash_download(conn, %{"rkey" => rkey}) do
    with {:ok, ava} <- Maraca.get_session_user(conn),
         scope = Scope.for_ava(ava),
         {:ok, file} <- Ybira.get_trashed_file(scope, rkey),
         {:ok, path} <- Ybira.blob_path(file) do
      FileServing.serve(conn, file, path)
    else
      {:error, :not_authenticated} -> redirect(conn, to: ~p"/login")
      {:error, :not_found} -> send_resp(conn, 404, "")
    end
  end

  def folder_zip(conn, %{"rkey" => rkey}) do
    with {:ok, ava} <- Maraca.get_session_user(conn),
         scope = Scope.for_ava(ava),
         {:ok, %{archive_name: name, entries: entries}} <- Ybira.collect_folder_zip_entries(scope, rkey) do
      ZipStream.stream_to_conn(conn, name, entries)
    else
      {:error, reason} ->
        send_zip_error(conn, reason, gettext("Esta pasta não tem arquivos para baixar."))
    end
  end

  def batch_download(conn, params) do
    file_rkeys = List.wrap(params["files"])
    folder_rkeys = List.wrap(params["folders"])

    with {:ok, ava} <- Maraca.get_session_user(conn),
         scope = Scope.for_ava(ava),
         {:ok, %{archive_name: name, entries: entries}} <-
           Ybira.collect_batch_zip_entries(scope, file_rkeys, folder_rkeys) do
      ZipStream.stream_to_conn(conn, name, entries)
    else
      {:error, reason} ->
        send_zip_error(conn, reason, gettext("Nenhum arquivo selecionado para baixar."))
    end
  end

  defp send_zip_error(conn, :not_authenticated, _empty_message), do: redirect(conn, to: ~p"/login")
  defp send_zip_error(conn, :forbidden, _empty_message), do: send_resp(conn, 403, "")
  defp send_zip_error(conn, :not_found, _empty_message), do: send_resp(conn, 404, "")
  defp send_zip_error(conn, :empty, message), do: send_resp(conn, 422, message)

  defp send_zip_error(conn, :too_many_files, _empty_message) do
    send_resp(conn, 413, gettext("Limite de 200 arquivos por download em pacote excedido."))
  end

  defp send_zip_error(conn, :too_large, _empty_message) do
    send_resp(conn, 413, gettext("Limite de 1 GB por download em pacote excedido."))
  end
end
