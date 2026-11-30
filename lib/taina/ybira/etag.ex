defmodule Taina.Ybira.Etag do
  @moduledoc """
  ETags for Ybira collections. Query bases follow the same readable-file
  rules as the collection contexts, so aggregates match the data exposed by
  their corresponding API endpoints.
  """

  import Ecto.Query

  alias Taina.Jaci.Photo
  alias Taina.Repo
  alias Taina.Ybira
  alias Taina.Ybira.Manifest
  alias Ypy.Scope
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder
  alias Ypy.Ybira.Queries, as: KernelQueries

  @type count :: non_neg_integer()
  @type etag :: String.t()
  @type rkey :: String.t()
  @type scope :: Scope.t()
  @type timestamp :: DateTime.t()

  @doc """
  O conteudo de uma pasta: os arquivos legiveis dela, as subpastas e os
  metadados de foto, porque os tres entram na resposta do `/contents` (o
  ETag que mente sobre o conjunto deixa o cliente com a lista velha).
  """
  @spec folder_files(scope(), nil | rkey()) :: {:ok, etag()} | {:error, :not_found | :forbidden}
  def folder_files(%Scope{} = scope, nil) do
    Repo.with_tekoa(scope.tekoa.public_id, fn ->
      files = scope |> readable_query() |> where([f], is_nil(f.folder_id))
      folders = scope |> readable_folders() |> where([p], is_nil(p.parent_id))
      {:ok, contents_tag(files, folders)}
    end)
  end

  def folder_files(%Scope{} = scope, folder_rkey) when is_binary(folder_rkey) do
    case Ybira.get_folder(scope, folder_rkey) do
      {:ok, folder} ->
        Repo.with_tekoa(scope.tekoa.public_id, fn ->
          files = scope |> readable_query() |> where([f], f.folder_id == ^folder.id)
          folders = scope |> readable_folders() |> where([p], p.parent_id == ^folder.id)
          {:ok, contents_tag(files, folders)}
        end)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "O conjunto legivel de fotos e videos (a grade e a linha do tempo)."
  @spec photos(scope()) :: {:ok, etag()} | {:error, term()}
  def photos(%Scope{} = scope) do
    Repo.with_tekoa(scope.tekoa.public_id, fn ->
      {:ok,
       scope
       |> readable_query()
       |> where([f], like(f.mime, "image/%") or like(f.mime, "video/%"))
       |> tag()}
    end)
  end

  @doc "O conjunto legivel inteiro (o manifesto de backup e os recentes)."
  @spec readable_files(scope()) :: {:ok, etag()} | {:error, term()}
  def readable_files(%Scope{} = scope) do
    Repo.with_tekoa(scope.tekoa.public_id, fn ->
      {:ok, scope |> readable_query() |> tag()}
    end)
  end

  @doc """
  The owner's mirror collection, including trashed files. Its fingerprint
  includes each file's trash state so trash and restore invalidate the tag.
  """
  @spec mirror_files(scope()) :: {:ok, etag()} | {:error, term()}
  def mirror_files(%Scope{} = scope) do
    Repo.with_tekoa(scope.tekoa.public_id, fn ->
      rows =
        scope
        |> Manifest.collection_query(:mirror)
        |> mirror_rows()

      digest =
        rows
        |> :erlang.term_to_binary()
        |> then(&:crypto.hash(:sha256, &1))
        |> Base.url_encode64(padding: false)

      {:ok, "W/\"mirror-#{digest}\""}
    end)
  end

  @doc "O token do ETag: a contagem e o maior `updated_at` em unix (0 quando o conjunto e vazio)."
  @spec token(count(), nil | timestamp()) :: etag()
  def token(count, nil) when is_integer(count), do: "W/\"#{count}-0\""
  def token(count, %DateTime{} = at) when is_integer(count), do: "W/\"#{count}-#{DateTime.to_unix(at)}\""

  @doc "O lixo da propria pessoa (a mesma base da listagem da lixeira)."
  @spec trash(scope()) :: {:ok, etag()} | {:error, term()}
  def trash(%Scope{} = scope) do
    Repo.with_tekoa(scope.tekoa.public_id, fn ->
      {:ok, scope |> trash_query() |> tag()}
    end)
  end

  # O `/contents` mede os dois lados da resposta: os arquivos (com os
  # metadados de foto, como acima) e as subpastas. Criar uma pasta dentro
  # nao mexe em arquivo nenhum, e o cliente teria que ver a pasta nova.
  defp contents_tag(files_query, folders_query) do
    files =
      Repo.one(
        from(f in files_query,
          left_join: p in Photo,
          on: p.file_id == f.id,
          select: %{count: count(f.id), file_last: max(f.updated_at), photo_last: max(p.updated_at)}
        )
      )

    folders = Repo.one(from(p in folders_query, select: %{count: count(p.id), last: max(p.updated_at)}))

    token(files.count + folders.count, latest([files.file_last, files.photo_last, folders.last]))
  end

  defp latest(dates) do
    case Enum.reject(dates, &is_nil/1) do
      [] -> nil
      dates -> Enum.max_by(dates, &DateTime.to_unix/1)
    end
  end

  # A mesma regra para pastas (o `/contents` lista as subpastas).
  defp readable_folders(%Scope{} = scope) do
    KernelQueries.readable_folder(
      from(p in Folder, where: p.tekoa_id == ^scope.tekoa.id and is_nil(p.apagado_em)),
      scope
    )
  end

  # A base e a regra de leitura do kernel no SQL, a mesma das listagens de
  # arquivo (`Ybira.list_recent`, `Jaci.list_photos`, manifesto): a publica
  # do manifesto, para as duas bases nao divergirem (e o 304 nao mentir).
  defp readable_query(%Scope{} = scope), do: Manifest.readable_query(scope)

  # A medida do conjunto: uma contagem e o maior `updated_at` dele. O join
  # com a foto do produto entra na mesma medida porque a rendicao muda
  # `jaci_photos.updated_at` (e nao o do arquivo): sem ela, um 304 depois do
  # worker mantinha o cliente em `"rendition": "pending"`.
  defp tag(query) do
    %{
      count: count,
      file_last: file_last,
      photo_last: photo_last
    } =
      Repo.one(
        from(f in query,
          left_join: p in Photo,
          on: p.file_id == f.id,
          select: %{count: count(f.id), file_last: max(f.updated_at), photo_last: max(p.updated_at)}
        )
      )

    token(count, latest([file_last, photo_last]))
  end

  defp mirror_rows(query) do
    Repo.all(
      from(f in query,
        left_join: p in Photo,
        on: p.file_id == f.id,
        order_by: [asc: f.id],
        select: {f.id, f.updated_at, f.apagado_em, p.updated_at}
      )
    )
  end

  defp trash_query(%Scope{} = scope) do
    from(f in File,
      where: f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and not is_nil(f.apagado_em)
    )
  end
end
