defmodule Taina.Ybira.Trash do
  @moduledoc false
  import Ecto.Query

  alias Taina.Keys
  alias Taina.Repo
  alias Taina.Ybira.Files
  alias Taina.Ybira.Folders
  alias Taina.Ybira.HashTombstone
  alias Taina.Ybira.Storage
  alias Taina.Ybira.Upload
  alias Taina.Ybira.Workers.Rendition
  alias Ypy.Maraca.Tekoa
  alias Ypy.Scope
  alias Ypy.Ybira, as: Kernel
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder
  alias Ypy.Ybira.Store, as: KernelStore

  require Logger

  @tipo_file "ypy.file.v0"
  @purge_delete_batch_size 500

  def delete_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.apagar(Repo, Keys.new(), scope, @tipo_file, rkey) end)
  end

  def delete_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, folder} <- Folders.fetch_owned_folder(scope, rkey),
           :ok <- soft_delete_tree(scope.tekoa.id, folder.id) do
        {:ok, :deleted}
      end
    end)
  end

  def empty_trash(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      files =
        Repo.all(
          from(f in File,
            where: f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and not is_nil(f.apagado_em)
          )
        )

      folder_ids =
        Repo.all(
          from(p in Folder,
            where: p.tekoa_id == ^scope.tekoa.id and p.dono_id == ^scope.ava.id and not is_nil(p.apagado_em),
            select: p.id
          )
        )

      with {:ok, file_count} <- purge_files(scope.tekoa.id, files),
           {:ok, folder_count} <- purge_folders(scope.tekoa.id, folder_ids) do
        {:ok, %{files: file_count, folders: folder_count}}
      end
    end)
  end

  def get_trashed_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope_read(scope, fn -> trashed_file(scope, rkey) end)
  end

  def list_trash(%Scope{} = scope, opts \\ []) do
    Repo.with_scope_read(scope, fn ->
      query =
        from(f in File,
          where: f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and not is_nil(f.apagado_em),
          order_by: [desc: f.rkey]
        )

      {:ok, Files.page(query, opts)}
    end)
  end

  def list_trash_folders(%Scope{} = scope) do
    Repo.with_scope_read(scope, fn ->
      folders =
        Repo.all(
          from(p in Folder,
            where: p.tekoa_id == ^scope.tekoa.id and p.dono_id == ^scope.ava.id and not is_nil(p.apagado_em),
            order_by: [desc: p.rkey]
          )
        )

      {:ok, folders}
    end)
  end

  def purge_deleted_files(%DateTime{} = cutoff) do
    with {:ok, files} <- Repo.with_system(fn -> purge_deleted_files_in_system(cutoff) end) do
      {:ok, length(files)}
    end
  end

  def purge_trash_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, file} <- fetch_trashed_owned_file(scope, rkey),
           {:ok, 1} <- purge_files(scope.tekoa.id, [file]) do
        {:ok, file}
      end
    end)
  end

  def purge_trash_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, folder} <- fetch_trashed_owned_folder(scope, rkey),
           {:ok, folder_ids} <- owned_subtree_folder_ids(scope, folder.id),
           {:ok, files} <- trashed_subtree_files(scope, folder_ids),
           {:ok, _folders} <- trashed_subtree_folders(scope, folder_ids),
           {:ok, _file_count} <- purge_files(scope.tekoa.id, files),
           {:ok, folder_count} <- purge_folders(scope.tekoa.id, folder_ids) do
        {:ok, %{folder: folder, folders: folder_count, files: length(files)}}
      end
    end)
  end

  def restore_file(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, file} <- Kernel.restaurar(Repo, Keys.new(), scope, @tipo_file, rkey) do
        restore_to_root_if_orphaned(scope, file)
      end
    end)
  end

  def restore_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, folder} <- fetch_trashed_owned_folder(scope, rkey) do
        restore_folder_subtree(scope, folder)
      end
    end)
  end

  defp delete_thumbnail_paths(paths) do
    Enum.reduce_while(Map.values(paths), :ok, fn path, :ok ->
      case Elixir.File.rm(path) do
        :ok -> {:cont, :ok}
        {:error, :enoent} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp delete_thumbnails(files, tekoa_public_ids) do
    files
    |> Enum.filter(&Files.media?(&1.mime))
    |> Enum.reduce_while(:ok, fn file, :ok ->
      paths = Rendition.thumbnail_paths(Map.fetch!(tekoa_public_ids, file.tekoa_id), file.rkey)

      case delete_thumbnail_paths(paths) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp fetch_trashed_owned_file(%Scope{} = scope, rkey) do
    case KernelStore.get_file(Repo, scope.tekoa.id, rkey, true) do
      nil ->
        {:error, :not_found}

      %File{} = file ->
        cond do
          file.dono_id != scope.ava.id -> {:error, :not_found}
          is_nil(file.apagado_em) -> {:error, :invalid_status}
          true -> {:ok, file}
        end
    end
  end

  defp owned_subtree_folder_ids(%Scope{} = scope, root_id) do
    case Repo.query(
           """
           WITH RECURSIVE subtree AS (
             SELECT id, parent_id, dono_id FROM ybira_folders
             WHERE id = $1 AND tekoa_id = $2
             UNION ALL
             SELECT f.id, f.parent_id, f.dono_id FROM ybira_folders f
             JOIN subtree s ON f.parent_id = s.id
             WHERE f.tekoa_id = $2
           )
           SELECT id, dono_id FROM subtree
           """,
           [root_id, scope.tekoa.id]
         ) do
      {:ok, %{rows: rows}} ->
        owned_subtree_result(rows, scope.ava.id)

      {:error, _reason} = error ->
        error
    end
  end

  defp owned_subtree_result(rows, owner_id) do
    case Enum.find(rows, fn [_id, row_owner_id] -> row_owner_id != owner_id end) do
      nil -> {:ok, Enum.map(rows, fn [id, _row_owner_id] -> id end)}
      _other_owner -> {:error, :not_found}
    end
  end

  defp purge_deleted_files_in_system(cutoff) do
    files =
      Repo.all(
        from(f in File, where: not is_nil(f.apagado_em) and f.apagado_em < ^cutoff),
        skip_tekoa_id: true
      )

    with :ok <- insert_hash_tombstones(files, skip_tekoa_id: true),
         :ok <- unlink_purged_upload_files(files, skip_tekoa_id: true),
         :ok <- delete_purged_files(files, cutoff, skip_tekoa_id: true),
         :ok <- delete_thumbnails(files, tekoa_public_ids(files, skip_tekoa_id: true)) do
      Repo.delete_all(
        from(p in Folder, where: not is_nil(p.apagado_em) and p.apagado_em < ^cutoff),
        skip_tekoa_id: true
      )

      Enum.each(Storage.bytes_per_tekoa(files), fn {tekoa_id, bytes} ->
        Storage.adjust_storage_used(tekoa_id, -bytes)
      end)

      _ = Storage.enqueue_blob_gc(Enum.map(files, & &1.blob_cid))

      {:ok, files}
    end
  end

  defp purge_files(_tekoa_id, []), do: {:ok, 0}

  defp purge_files(tekoa_id, files) do
    ids = Enum.map(files, & &1.id)
    bytes = Enum.reduce(files, 0, &(&1.tamanho + &2))

    with :ok <- insert_hash_tombstones(files),
         :ok <- unlink_purged_upload_files(files),
         {:ok, count} <- delete_owned_purge_files(tekoa_id, ids, length(files)),
         :ok <- purge_file_side_effects(tekoa_id, files, bytes) do
      {:ok, count}
    end
  end

  defp unlink_purged_upload_files(files, repo_opts \\ []) do
    ids = Enum.map(files, & &1.id)

    {_count, _rows} =
      Repo.update_all(from(upload in Upload, where: upload.file_id in ^ids), [set: [file_id: nil]], repo_opts)

    :ok
  end

  defp delete_owned_purge_files(tekoa_id, ids, expected_count) do
    count =
      ids
      |> Enum.chunk_every(@purge_delete_batch_size)
      |> delete_owned_purge_batches(tekoa_id, 0)

    if count == expected_count, do: {:ok, count}, else: {:error, :not_found}
  end

  defp delete_owned_purge_batches([], _tekoa_id, count), do: count

  defp delete_owned_purge_batches([ids | batches], tekoa_id, count) do
    {deleted, _} =
      Repo.delete_all(
        from(f in File,
          where: f.tekoa_id == ^tekoa_id and f.id in ^ids and not is_nil(f.apagado_em)
        )
      )

    delete_owned_purge_batches(batches, tekoa_id, count + deleted)
  end

  defp purge_file_side_effects(tekoa_id, files, bytes) do
    tekoa = Repo.get!(Tekoa, tekoa_id)

    with :ok <- delete_thumbnails(files, %{tekoa_id => tekoa.public_id}) do
      Storage.adjust_storage_used(tekoa_id, -bytes)
      # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
      {:ok, _queued} = Storage.enqueue_blob_gc(Enum.map(files, & &1.blob_cid))
      :ok
    end
  end

  defp delete_purged_files([], _cutoff, _opts), do: :ok

  defp delete_purged_files(files, cutoff, opts) do
    count =
      files
      |> Enum.map(& &1.id)
      |> Enum.chunk_every(@purge_delete_batch_size)
      |> delete_purged_batches(cutoff, opts, 0)

    if count == length(files), do: :ok, else: {:error, :not_found}
  end

  defp delete_purged_batches([], _cutoff, _opts, count), do: count

  defp delete_purged_batches([ids | batches], cutoff, opts, count) do
    {deleted, _} =
      Repo.delete_all(
        from(f in File,
          where: f.id in ^ids and not is_nil(f.apagado_em) and f.apagado_em < ^cutoff
        ),
        opts
      )

    delete_purged_batches(batches, cutoff, opts, count + deleted)
  end

  defp insert_hash_tombstones(files, opts \\ [])

  defp insert_hash_tombstones([], _opts), do: :ok

  defp insert_hash_tombstones(files, opts) do
    inserted_at = DateTime.truncate(DateTime.utc_now(), :second)

    entries =
      Enum.map(files, fn %File{} = file ->
        %{
          tekoa_id: file.tekoa_id,
          dono_id: file.dono_id,
          hash: file.hash,
          inserted_at: inserted_at
        }
      end)

    insert_opts =
      Keyword.merge(
        [
          on_conflict: :nothing,
          conflict_target: [:tekoa_id, :dono_id, :hash]
        ],
        opts
      )

    _inserted = Storage.insert_all_in_batches(entries, HashTombstone, insert_opts)
    :ok
  end

  defp purge_folders(_tekoa_id, []), do: {:ok, 0}

  defp purge_folders(tekoa_id, folder_ids) do
    {count, _deleted} =
      Repo.delete_all(from(f in Folder, where: f.tekoa_id == ^tekoa_id and f.id in ^folder_ids))

    if count == length(folder_ids), do: {:ok, count}, else: {:error, :not_found}
  end

  def trash_stats(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      stats =
        Repo.one(
          from(f in File,
            where: f.tekoa_id == ^scope.tekoa.id and not is_nil(f.apagado_em),
            select: %{count: count(f.id), bytes: sum(f.tamanho)}
          )
        )

      {:ok, %{count: stats.count, bytes: Storage.to_integer(stats.bytes)}}
    end)
  end

  defp tekoa_public_ids(files, opts) do
    tekoa_ids = for %File{mime: mime, tekoa_id: tekoa_id} <- files, Files.media?(mime), do: tekoa_id
    tekoa_ids = Enum.uniq(tekoa_ids)

    from(t in Tekoa, where: t.id in ^tekoa_ids, select: {t.id, t.public_id})
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    |> Repo.all(opts)
    |> Map.new()
  end

  defp trashed_file(%Scope{} = scope, rkey) do
    case KernelStore.get_file(Repo, scope.tekoa.id, rkey, true) do
      %File{dono_id: dono_id} = file when dono_id == scope.ava.id -> {:ok, file}
      _ -> {:error, :not_found}
    end
  end

  defp trashed_subtree_folders(%Scope{} = scope, folder_ids) do
    folders = Repo.all(from(f in Folder, where: f.tekoa_id == ^scope.tekoa.id and f.id in ^folder_ids))

    if length(folders) == length(folder_ids) and
         Enum.all?(folders, &(&1.dono_id == scope.ava.id and not is_nil(&1.apagado_em))) do
      {:ok, folders}
    else
      {:error, :invalid_status}
    end
  end

  defp trashed_subtree_files(%Scope{} = scope, folder_ids) do
    files = Repo.all(from(f in File, where: f.tekoa_id == ^scope.tekoa.id and f.folder_id in ^folder_ids))

    if Enum.all?(files, &(&1.dono_id == scope.ava.id and not is_nil(&1.apagado_em))) do
      {:ok, files}
    else
      {:error, :invalid_status}
    end
  end

  defp soft_delete_tree(tekoa_id, root_id) do
    with {:ok, folder_ids} <- descendant_folder_ids(root_id),
         {:ok, subtree_ids} <- subtree_folder_ids(root_id) do
      now = batch_timestamp(tekoa_id, subtree_ids)

      Repo.update_all(
        from(f in File,
          where: f.tekoa_id == ^tekoa_id and f.folder_id in ^folder_ids and is_nil(f.apagado_em)
        ),
        set: [apagado_em: now]
      )

      Repo.update_all(
        from(p in Folder,
          where: p.tekoa_id == ^tekoa_id and p.id in ^folder_ids and is_nil(p.apagado_em)
        ),
        set: [apagado_em: now]
      )

      :ok
    end
  end

  defp descendant_folder_ids(root_id) do
    case Repo.query(
           """
           WITH RECURSIVE subtree AS (
             SELECT id FROM ybira_folders WHERE id = $1
             UNION ALL
             SELECT f.id FROM ybira_folders f
             JOIN subtree s ON f.parent_id = s.id
             WHERE f.apagado_em IS NULL
           )
           SELECT id FROM subtree
           """,
           [root_id]
         ) do
      {:ok, %{rows: rows}} -> {:ok, List.flatten(rows)}
      {:error, _reason} = error -> error
    end
  end

  defp batch_timestamp(_tekoa_id, []), do: agora()

  defp batch_timestamp(tekoa_id, subtree_ids) do
    file_last =
      Repo.one(
        from(f in File,
          where: f.tekoa_id == ^tekoa_id and f.folder_id in ^subtree_ids and not is_nil(f.apagado_em),
          select: max(f.apagado_em)
        )
      )

    folder_last =
      Repo.one(
        from(p in Folder,
          where: p.tekoa_id == ^tekoa_id and p.id in ^subtree_ids and not is_nil(p.apagado_em),
          select: max(p.apagado_em)
        )
      )

    case Enum.reject([file_last, folder_last], &is_nil/1) do
      [] -> agora()
      taken -> maybe_bump_until_after(agora(), Enum.max_by(taken, &DateTime.to_unix/1))
    end
  end

  defp maybe_bump_until_after(%DateTime{} = candidate, %DateTime{} = taken) do
    if DateTime.after?(candidate, taken), do: candidate, else: DateTime.shift(taken, second: 1)
  end

  defp fetch_trashed_owned_folder(%Scope{} = scope, rkey) do
    case KernelStore.get_folder(Repo, scope.tekoa.id, rkey, true) do
      nil ->
        {:error, :not_found}

      folder ->
        cond do
          folder.dono_id != scope.ava.id -> {:error, :not_found}
          is_nil(folder.apagado_em) -> {:error, :invalid_status}
          true -> {:ok, folder}
        end
    end
  end

  defp restore_folder_subtree(%Scope{} = scope, folder) do
    with {:ok, folder_ids} <- subtree_folder_ids(folder.id) do
      Repo.update_all(
        from(p in Folder, where: p.id in ^folder_ids and p.apagado_em == ^folder.apagado_em),
        set: [apagado_em: nil]
      )

      Repo.update_all(
        from(f in File, where: f.folder_id in ^folder_ids and f.apagado_em == ^folder.apagado_em),
        set: [apagado_em: nil]
      )

      folder = Repo.one!(from(p in Folder, where: p.id == ^folder.id))
      restore_to_root_if_orphaned(scope, folder)
    end
  end

  defp subtree_folder_ids(root_id) do
    case Repo.query(
           """
           WITH RECURSIVE subtree AS (
             SELECT id FROM ybira_folders WHERE id = $1
             UNION ALL
             SELECT f.id FROM ybira_folders f
             JOIN subtree s ON f.parent_id = s.id
           )
           SELECT id FROM subtree
           """,
           [root_id]
         ) do
      {:ok, %{rows: rows}} -> {:ok, List.flatten(rows)}
      {:error, _reason} = error -> error
    end
  end

  defp restore_to_root_if_orphaned(_scope, %File{folder_id: nil} = file), do: {:ok, file}

  defp restore_to_root_if_orphaned(%Scope{} = scope, %File{} = file) do
    if folder_orphaned?(file.folder_id) do
      Logger.info("Ybira: arquivo restaurado solto na raiz, a pasta dele está na lixeira",
        file_id: file.id,
        reason: "folder_id=#{file.folder_id}"
      )

      Kernel.mover(Repo, Keys.new(), scope, file.rkey, nil)
    else
      {:ok, file}
    end
  end

  defp restore_to_root_if_orphaned(_scope, %Folder{parent_id: nil} = folder), do: {:ok, folder}

  defp restore_to_root_if_orphaned(_scope, %Folder{} = folder) do
    if folder_orphaned?(folder.parent_id) do
      Logger.info("Ybira: pasta restaurada solta na raiz, a pasta-pai está na lixeira",
        reason: "folder_id=#{folder.id} parent_id=#{folder.parent_id}"
      )

      Repo.update(Folder.changeset(folder, %{parent_id: nil}))
    else
      {:ok, folder}
    end
  end

  defp folder_orphaned?(folder_id) do
    case Repo.one(from(p in Folder, where: p.id == ^folder_id)) do
      nil -> true
      %Folder{apagado_em: nil} -> false
      %Folder{} -> true
    end
  end

  defp agora, do: DateTime.truncate(DateTime.utc_now(), :second)
end
