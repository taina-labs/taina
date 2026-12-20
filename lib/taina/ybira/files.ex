defmodule Taina.Ybira.Files do
  @moduledoc false
  import Ecto.Query

  alias Taina.Blobs
  alias Taina.Jaci.Photo
  alias Taina.Keys
  alias Taina.Repo
  alias Taina.Ybira.BlobLock
  alias Taina.Ybira.Folders
  alias Taina.Ybira.HashTombstone
  alias Taina.Ybira.MimeDetector
  alias Taina.Ybira.Storage
  alias Taina.Ybira.Workers.Rendition
  alias Ypy.BlobStore.Disk
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Store
  alias Ypy.Scope
  alias Ypy.Ybira, as: Kernel
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder
  alias Ypy.Ybira.Queries, as: KernelQueries
  alias Ypy.Ybira.Store, as: KernelStore

  require Logger

  @default_limit 50
  @tipo_file "ypy.file.v0"
  @tipo_folder "ypy.folder.v0"
  @chunk_bytes 65_536
  @folder_path_max_depth 32

  def donos_public_ids(%Scope{} = scope, dono_ids) when is_list(dono_ids) do
    Repo.with_scope(scope, fn ->
      ids = dono_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

      donos = Repo.all(from(a in Ava, where: a.id in ^ids, select: {a.id, a.public_id}))

      {:ok, Map.new(donos)}
    end)
  end

  def fetch_access_target(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> access_target(scope, rkey) end)
  end

  def file_folder_rkey(_scope, %File{folder_id: nil}), do: {:error, :no_folder}

  def file_folder_rkey(%Scope{} = scope, %File{folder_id: folder_id}) when is_integer(folder_id) do
    Repo.with_scope(scope, fn -> Folders.folder_rkey_visivel(scope, folder_id) end)
  end

  def files_folder_rkeys(%Scope{} = scope, files) when is_list(files) do
    Repo.with_scope(scope, fn ->
      folder_ids = files |> Enum.map(& &1.folder_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

      concessoes = Store.concessoes_ativas(Repo, scope.tekoa.id, scope.ava.id)

      readable_rkeys = Folders.readable_folder_rkeys(scope, folder_ids, concessoes)

      {:ok,
       Map.new(files, fn %File{id: id, folder_id: folder_id} ->
         {id, Map.get(readable_rkeys, folder_id, nil)}
       end)}
    end)
  end

  def get_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope_read(scope, fn -> Kernel.get_file(Repo, scope, rkey) end)
  end

  def file_by_hash(%Scope{} = scope, hash) when is_binary(hash) do
    Repo.with_scope(scope, fn ->
      case live_file_by_hash(scope, hash) do
        %File{} = file ->
          {:ok, {:present, file}}

        nil ->
          owner_hash_lookup_fallback(scope, hash)
      end
    end)
  end

  def list_files(%Scope{} = scope, folder_rkey \\ nil, opts \\ []) do
    Repo.with_scope_read(scope, fn ->
      {:ok, page(files_query(scope, folder_rkey), opts)}
    end)
  end

  def list_recent(%Scope{} = scope, opts \\ []) do
    limit = Keyword.get(opts, :limit, 4)

    Repo.with_scope_read(scope, fn ->
      files =
        scope
        |> readable_files_query()
        |> order_by([f], desc: f.rkey)
        |> limit(^limit)
        # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
        |> Repo.all()

      {:ok, files}
    end)
  end

  def move_file(%Scope{} = scope, rkey, folder_rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.mover(Repo, Keys.new(), scope, rkey, folder_rkey) end)
  end

  def photo_metadata(%Scope{} = scope, %File{} = file) do
    Repo.with_scope_read(scope, fn ->
      {:ok, photo_metadata(file.id)}
    end)
  end

  def photos_metadata(%Scope{} = scope, file_ids) when is_list(file_ids) do
    Repo.with_scope_read(scope, fn ->
      photos = Repo.all(from(p in Photo, where: p.file_id in ^file_ids))
      {:ok, Map.new(photos, fn p -> {p.file_id, p.metadata || %{}} end)}
    end)
  end

  def public_resource_names(%Scope{} = scope, resources) when is_list(resources) do
    file_rkeys = resource_rkeys(resources, @tipo_file)
    folder_rkeys = resource_rkeys(resources, @tipo_folder)

    Repo.with_scope(scope, fn ->
      file_names =
        if file_rkeys == [] do
          []
        else
          Repo.all(
            from(f in File,
              where:
                f.tekoa_id == ^scope.tekoa.id and f.rkey in ^file_rkeys and f.zona == :praca and
                  is_nil(f.apagado_em),
              select: {{@tipo_file, f.rkey}, f.nome}
            )
          )
        end

      folder_names =
        if folder_rkeys == [] do
          []
        else
          Repo.all(
            from(f in Folder,
              where:
                f.tekoa_id == ^scope.tekoa.id and f.rkey in ^folder_rkeys and f.zona == :praca and
                  is_nil(f.apagado_em),
              select: {{@tipo_folder, f.rkey}, f.nome}
            )
          )
        end

      {:ok, Map.new(file_names ++ folder_names)}
    end)
  end

  def publicar_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.publicar(Repo, Keys.new(), scope, @tipo_file, rkey) end)
  end

  def rename_file(%Scope{} = scope, rkey, new_name) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.renomear(Repo, Keys.new(), scope, @tipo_file, rkey, new_name) end)
  end

  defp access_target(%Scope{} = scope, rkey) do
    case KernelStore.get_file(Repo, scope.tekoa.id, rkey) do
      nil -> {:error, :not_found}
      file -> access_target_readable(scope, rkey, file)
    end
  end

  defp owner_hash_suppressed?(%Scope{} = scope, hash) do
    trashed_file? =
      Repo.exists?(
        from(f in File,
          where:
            f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and f.hash == ^hash and
              not is_nil(f.apagado_em)
        )
      )

    trashed_file? or
      Repo.exists?(
        from(t in HashTombstone,
          where: t.tekoa_id == ^scope.tekoa.id and t.dono_id == ^scope.ava.id and t.hash == ^hash
        )
      )
  end

  defp live_file_by_hash(%Scope{} = scope, hash) do
    Repo.one(
      from(f in File,
        where:
          f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and f.hash == ^hash and
            is_nil(f.apagado_em),
        order_by: [desc: f.rkey],
        limit: 1
      )
    )
  end

  defp owner_hash_lookup_fallback(%Scope{} = scope, hash) do
    if owner_hash_suppressed?(scope, hash) do
      {:ok, :suppressed}
    else
      {:error, :not_found}
    end
  end

  defp access_target_readable(%Scope{} = scope, rkey, file) do
    if Kernel.readable?(Repo, scope, @tipo_file, rkey) do
      {:error, :already_readable}
    else
      owner = Repo.preload(file, dono: :tekoa).dono
      {:ok, %{owner: owner, rkey: rkey, nome: file.nome}}
    end
  end

  defp blob_cid(path) do
    case Elixir.File.open(path, [:read, :binary]) do
      {:ok, dev} ->
        try do
          {:ok, cid_of_stream(dev, :crypto.hash_init(:sha256))}
        after
          :file.close(dev)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp blob_size_allowed?(size) do
    if size <= Storage.max_blob_size(), do: :ok, else: {:error, :blob_too_large}
  end

  defp cid_of_stream(dev, hash) do
    case :file.read(dev, @chunk_bytes) do
      {:ok, chunk} -> cid_of_stream(dev, :crypto.hash_update(hash, chunk))
      :eof -> Ypy.Cid.from_digest(:crypto.hash_final(hash), Ypy.Cid.raw())
      {:error, reason} -> {:error, reason}
    end
  end

  def image?("image/" <> _rest), do: true

  def image?(_mime), do: false

  def video?("video/" <> _rest), do: true

  def video?(_mime), do: false

  def media?(mime), do: image?(mime) or video?(mime)

  defp locked_upload(%Scope{} = scope, temporary_path, size, opts, cid, success_callback, require_active_owner?) do
    result =
      BlobLock.run(Ypy.Cid.to_string(cid), fn ->
        upload_locked_blob(scope, temporary_path, size, opts, cid, success_callback, require_active_owner?)
      end)

    finish_locked_upload(result)
  end

  defp upload_locked_blob(scope, temporary_path, size, opts, cid, success_callback, require_active_owner?) do
    result =
      case Kernel.put_upload_blob(Blobs.new(), temporary_path) do
        {:ok, ^cid} ->
          Repo.with_tekoa_context(scope.tekoa.public_id, fn ->
            Kernel.commit_upload(
              Repo,
              Keys.new(),
              scope,
              cid,
              size,
              opts
              |> maybe_put_upload_success_callback(success_callback)
              |> Keyword.put(:require_active_owner, require_active_owner?)
            )
          end)

        {:ok, different_cid} ->
          {:error, {:blob_changed, different_cid}}

        {:error, _reason} = error ->
          error
      end

    handle_locked_upload_result(result, cid)
  catch
    kind, reason ->
      stacktrace = __STACKTRACE__
      compensate_safely(cid)
      :erlang.raise(kind, reason, stacktrace)
  end

  defp handle_locked_upload_result({:error, {:blob_changed, _different_cid}} = result, _cid), do: result

  defp handle_locked_upload_result({:error, _reason} = error, cid) do
    compensate_safely(cid)
    error
  end

  defp handle_locked_upload_result(result, _cid), do: result

  defp finish_locked_upload({:error, {:blob_changed, different_cid}}) do
    BlobLock.run(Ypy.Cid.to_string(different_cid), fn -> compensate_safely(different_cid) end)
    {:error, :blob_changed}
  end

  defp finish_locked_upload(result), do: result

  defp preflight_upload_capacity(%Scope{} = scope, size) do
    case Repo.with_scope(scope, fn -> capacity_result(scope, size) end) do
      {:ok, :ok} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp capacity_result(%Scope{} = scope, size) do
    case Storage.quota_check(scope.tekoa.id, size) do
      :ok -> {:ok, :ok}
      {:error, reason} -> {:error, reason}
    end
  end

  defp compensate_orphan_blob(cid) do
    cid_string = Ypy.Cid.to_string(cid)

    if not Storage.blob_referenced?(cid_string) do
      case Disk.delete(Blobs.new(), cid) do
        :ok ->
          :ok

        {:error, :not_found} ->
          :ok

        {:error, reason} ->
          Logger.warning("Ybira: failed to remove an unreferenced upload blob",
            blob_cid: cid_string,
            reason: inspect(reason)
          )
      end
    end

    :ok
  end

  defp compensate_safely(cid) do
    compensate_orphan_blob(cid)
  catch
    _kind, _reason -> :ok
  end

  defp maybe_put_upload_success_callback(opts, nil), do: opts

  defp maybe_put_upload_success_callback(opts, callback), do: Keyword.put(opts, :success_callback, callback)

  defp maybe_enqueue_rendition(%Scope{} = scope, %File{} = file) do
    if media?(file.mime) do
      %{file_id: file.id, tekoa_public_id: scope.tekoa.public_id}
      |> Rendition.new()
      |> Oban.insert()
    end
  end

  def readable_files_query(%Scope{} = scope) do
    KernelQueries.readable(from(f in File, where: f.tekoa_id == ^scope.tekoa.id and is_nil(f.apagado_em)), scope)
  end

  def tirar_file_da_praca(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.tirar_da_praca(Repo, Keys.new(), scope, @tipo_file, rkey) end)
  end

  defp resource_rkeys(resources, tipo) do
    rkeys = for {^tipo, rkey} when is_binary(rkey) <- resources, do: rkey
    Enum.uniq(rkeys)
  end

  defp photo_metadata(file_id) do
    case Repo.one(from(p in Photo, where: p.file_id == ^file_id)) do
      nil -> %{}
      photo -> photo.metadata || %{}
    end
  end

  def upload(%Scope{} = scope, temporary_path, opts \\ []) do
    with {:ok, file} <- upload_pipeline(scope, temporary_path, opts, nil, false) do
      maybe_enqueue_rendition(scope, file)
      {:ok, file}
    end
  end

  def upload_with_success(%Scope{} = scope, temporary_path, opts, success_callback)
      when is_function(success_callback, 1) do
    upload_pipeline(scope, temporary_path, opts, success_callback, true)
  end

  defp upload_pipeline(%Scope{} = scope, temporary_path, opts, success_callback, require_active_owner?) do
    opts = [
      mime: MimeDetector.detect(temporary_path),
      nome: Keyword.get(opts, :filename, Path.basename(temporary_path)),
      folder: Keyword.get(opts, :folder_rkey),
      relative_path: Keyword.get(opts, :relative_path)
    ]

    with {:ok, %{size: size}} <- Elixir.File.stat(temporary_path),
         :ok <- blob_size_allowed?(size),
         {:ok, cid} <- blob_cid(temporary_path),
         :ok <- preflight_upload_capacity(scope, size),
         {:ok, folder_rkey} <- resolve_upload_folder(scope, Keyword.get(opts, :relative_path), Keyword.get(opts, :folder)) do
      opts = Keyword.put(opts, :folder, folder_rkey)
      locked_upload(scope, temporary_path, size, opts, cid, success_callback, require_active_owner?)
    end
  end

  defp resolve_upload_folder(scope, relative_path, destination_rkey) do
    with {:ok, names} <- relative_folder_names(relative_path),
         {:ok, folder} <- ensure_folder_path(scope, names, destination_rkey) do
      {:ok, folder_rkey(folder, destination_rkey)}
    end
  end

  defp folder_rkey(nil, destination_rkey), do: destination_rkey

  defp folder_rkey(%Folder{rkey: rkey}, _destination_rkey), do: rkey

  defp relative_folder_names(path) when path in [nil, ""], do: {:ok, []}

  defp relative_folder_names(path) when is_binary(path) do
    segments = String.split(path, "/")

    if String.valid?(path) and length(segments) <= @folder_path_max_depth + 1 and
         Enum.all?(segments, &valid_relative_segment?/1) do
      {:ok, Enum.drop(segments, -1)}
    else
      {:error, :invalid_relative_path}
    end
  end

  defp valid_relative_segment?(segment) do
    segment not in ["", ".", ".."] and String.valid?(segment) and String.length(segment) <= 255 and
      not String.contains?(segment, <<0>>)
  end

  defp ensure_folder_path(_scope, [], _destination_rkey), do: {:ok, nil}

  defp ensure_folder_path(scope, names, destination_rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, parent} <- owned_upload_folder(scope, destination_rkey) do
        Enum.reduce_while(names, {:ok, parent}, &ensure_upload_folder_step(scope, &1, &2))
      end
    end)
  end

  defp ensure_upload_folder_step(scope, name, {:ok, parent}) do
    case find_or_create_upload_folder(scope, name, parent) do
      {:ok, folder} -> {:cont, {:ok, folder}}
      {:error, _reason} = error -> {:halt, error}
    end
  end

  defp owned_upload_folder(_scope, nil), do: {:ok, nil}

  defp owned_upload_folder(scope, rkey), do: Folders.fetch_owned_folder(scope, rkey)

  defp find_or_create_upload_folder(scope, name, parent) do
    case owned_child_folder(scope, name, parent) do
      %Folder{} = folder ->
        {:ok, folder}

      nil ->
        Kernel.criar_pasta(Repo, Keys.new(), scope, name, parent: parent && parent.rkey)
    end
  end

  defp owned_child_folder(scope, name, nil) do
    Repo.one(
      from(p in Folder,
        where:
          p.tekoa_id == ^scope.tekoa.id and p.dono_id == ^scope.ava.id and is_nil(p.parent_id) and
            is_nil(p.apagado_em) and p.nome == ^name,
        order_by: [desc: p.rkey],
        limit: 1
      )
    )
  end

  defp owned_child_folder(scope, name, %Folder{id: parent_id}) do
    Repo.one(
      from(p in Folder,
        where:
          p.tekoa_id == ^scope.tekoa.id and p.dono_id == ^scope.ava.id and p.parent_id == ^parent_id and
            is_nil(p.apagado_em) and p.nome == ^name,
        order_by: [desc: p.rkey],
        limit: 1
      )
    )
  end

  def files_query(%Scope{} = scope, nil) do
    scope
    |> base()
    |> where([f], is_nil(f.folder_id))
  end

  def files_query(%Scope{} = scope, %Folder{} = folder) do
    scope
    |> base()
    |> where([f], f.folder_id == ^folder.id)
  end

  def files_query(%Scope{} = scope, rkey) when is_binary(rkey) do
    case KernelStore.get_folder(Repo, scope.tekoa.id, rkey) do
      nil -> where(base(scope), [f], false)
      folder -> files_query(scope, folder)
    end
  end

  def base(%Scope{} = scope) do
    KernelQueries.readable(
      from(f in File, where: f.tekoa_id == ^scope.tekoa.id and is_nil(f.apagado_em), order_by: [desc: f.rkey]),
      scope
    )
  end

  def page(query, opts) do
    limit = Keyword.get(opts, :limit, @default_limit)

    query =
      case Keyword.get(opts, :after_cursor) do
        nil -> query
        cursor when is_binary(cursor) -> where(query, [f], f.rkey < ^cursor)
      end

    rows =
      query
      |> limit(^(limit + 1))
      # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
      |> Repo.all()

    if length(rows) > limit do
      page = Enum.take(rows, limit)
      %{items: page, next_cursor: List.last(page).rkey}
    else
      %{items: rows, next_cursor: nil}
    end
  end
end
