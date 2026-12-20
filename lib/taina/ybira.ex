defmodule Taina.Ybira do
  @moduledoc """
  Public facade for file, folder, trash, and storage operations.
  """

  alias Taina.Ybira.Files
  alias Taina.Ybira.Folders
  alias Taina.Ybira.Storage
  alias Taina.Ybira.Trash
  alias Taina.Ybira.ZipEntries
  alias Ypy.Scope
  alias Ypy.Ybira.File

  @type datetime :: DateTime.t()
  @type file :: File.t()
  @type id :: integer()
  @type metadata :: map()
  @type opts :: keyword()
  @type path :: Path.t()
  @type scope :: Scope.t()
  @type text :: String.t()

  @doc "Delegates the blob_path operation to its Ybira submodule."
  @spec blob_path(file()) :: {:ok, path()} | {:error, :not_found}
  defdelegate blob_path(file), to: Storage

  @doc "Delegates the blob_referenced? operation to its Ybira submodule."
  @spec blob_referenced?(text()) :: boolean()
  defdelegate blob_referenced?(blob_cid), to: Storage

  @doc "Delegates the check_capacity operation to its Ybira submodule."
  defdelegate check_capacity(scope, byte_size), to: Storage

  @doc "Delegates the collect_batch_zip_entries operation to its Ybira submodule."
  @spec collect_batch_zip_entries(scope(), [text()], [text()]) ::
          {:ok, %{archive_name: text(), entries: [map()]}} | {:error, term()}
  defdelegate collect_batch_zip_entries(scope, file_rkeys, folder_rkeys), to: ZipEntries

  @doc "Delegates the collect_folder_zip_entries operation to its Ybira submodule."
  @spec collect_folder_zip_entries(scope(), text()) ::
          {:ok, %{archive_name: text(), entries: [map()]}} | {:error, term()}
  defdelegate collect_folder_zip_entries(scope, folder_rkey), to: ZipEntries

  @doc "Delegates the count_files operation to its Ybira submodule."
  defdelegate count_files(scope), to: Storage

  @doc "Delegates the count_photos operation to its Ybira submodule."
  defdelegate count_photos(scope), to: Storage

  @doc "Delegates the create_folder operation to its Ybira submodule."
  defdelegate create_folder(scope, attrs), to: Folders

  @doc "Delegates the delete_file operation to its Ybira submodule."
  defdelegate delete_file(scope, rkey), to: Trash

  @doc "Delegates the delete_folder operation to its Ybira submodule."
  defdelegate delete_folder(scope, rkey), to: Trash

  @doc "Delegates the donos_public_ids operation to its Ybira submodule."
  @spec donos_public_ids(scope(), [id()]) :: {:ok, %{id() => text()}}
  defdelegate donos_public_ids(scope, dono_ids), to: Files

  @doc "Purga definitivamente todos os arquivos e pastas da lixeira do morador."
  defdelegate empty_trash(scope), to: Trash

  @doc "Delegates the enqueue_blob_gc operation to its Ybira submodule."
  @spec enqueue_blob_gc([text()]) :: {:ok, non_neg_integer()}
  defdelegate enqueue_blob_gc(blob_cids), to: Storage

  @doc "Delegates the fetch_access_target operation to its Ybira submodule."
  defdelegate fetch_access_target(scope, rkey), to: Files

  @doc "Delegates the file_folder_rkey operation to its Ybira submodule."
  @spec file_folder_rkey(scope(), file()) ::
          {:ok, text()} | {:error, :no_folder | :not_found | :forbidden}
  defdelegate file_folder_rkey(scope, file), to: Files

  @doc "Delegates the files_folder_rkeys operation to its Ybira submodule."
  @spec files_folder_rkeys(scope(), [file()]) :: {:ok, %{id() => nil | text()}}
  defdelegate files_folder_rkeys(scope, files), to: Files

  @doc "Delegates the folder_item_counts operation to its Ybira submodule."
  defdelegate folder_item_counts(scope, folder_ids), to: Folders

  @doc "Delegates the folder_path operation to its Ybira submodule."
  @spec folder_path(scope(), text()) :: {:ok, [%{rkey: text(), nome: text()}]} | {:error, :not_found}
  defdelegate folder_path(scope, folder_rkey), to: Folders

  @doc "Delegates the gc_blobs operation to its Ybira submodule."
  @spec gc_blobs(datetime()) :: {:ok, %{deleted: non_neg_integer(), kept: non_neg_integer()}}
  defdelegate gc_blobs(cutoff), to: Storage

  @doc "Delegates the get_file operation to its Ybira submodule."
  defdelegate get_file(scope, rkey), to: Files

  @doc "Delegates the file_by_hash operation to its Ybira submodule."
  @spec file_by_hash(scope(), text()) ::
          {:ok, {:present, file()} | :suppressed} | {:error, :not_found}
  defdelegate file_by_hash(scope, hash), to: Files

  @doc "Delegates the get_folder operation to its Ybira submodule."
  defdelegate get_folder(scope, rkey), to: Folders

  @doc "Delegates the get_trashed_file operation to its Ybira submodule."
  defdelegate get_trashed_file(scope, rkey), to: Trash

  @doc "Delegates the list_files operation to its Ybira submodule."
  defdelegate list_files(scope, folder_rkey \\ nil, opts \\ []), to: Files

  @doc "Delegates the list_folder_contents operation to its Ybira submodule."
  defdelegate list_folder_contents(scope, folder_rkey \\ nil, opts \\ []), to: Folders

  @doc "Delegates the list_folders operation to its Ybira submodule."
  defdelegate list_folders(scope), to: Folders

  @doc "Delegates the list_recent operation to its Ybira submodule."
  defdelegate list_recent(scope, opts \\ []), to: Files

  @doc "Delegates the list_trash operation to its Ybira submodule."
  defdelegate list_trash(scope, opts \\ []), to: Trash

  @doc "Delegates the list_trash_folders operation to its Ybira submodule."
  defdelegate list_trash_folders(scope), to: Trash

  @doc "Delegates the max_blob_size operation to its Ybira submodule."
  @spec max_blob_size() :: pos_integer()
  defdelegate max_blob_size(), to: Storage

  @doc "Delegates the move_file operation to its Ybira submodule."
  defdelegate move_file(scope, rkey, folder_rkey), to: Files

  @doc "Delegates the move_folder operation to its Ybira submodule."
  defdelegate move_folder(scope, rkey, new_parent_rkey), to: Folders

  @doc "Delegates the pending_job_counts operation to its Ybira submodule."
  defdelegate pending_job_counts(), to: Storage

  @doc "Delegates the photo_metadata operation to its Ybira submodule."
  @spec photo_metadata(scope(), file()) :: {:ok, metadata()} | {:error, term()}
  defdelegate photo_metadata(scope, file), to: Files

  @doc "Delegates the photos_metadata operation to its Ybira submodule."
  @spec photos_metadata(scope(), [id()]) :: {:ok, %{id() => metadata()}} | {:error, term()}
  defdelegate photos_metadata(scope, file_ids), to: Files

  @doc "Delegates the public_resource_names operation to its Ybira submodule."
  defdelegate public_resource_names(scope, resources), to: Files

  @doc "Delegates the publicar_file operation to its Ybira submodule."
  defdelegate publicar_file(scope, rkey), to: Files

  @doc "Delegates the publicar_folder operation to its Ybira submodule."
  defdelegate publicar_folder(scope, rkey), to: Folders

  @doc "Delegates the purge_deleted_files operation to its Ybira submodule."
  defdelegate purge_deleted_files(cutoff), to: Trash

  @doc "Delegates the purge_trash_file operation to its Ybira submodule."
  defdelegate purge_trash_file(scope, rkey), to: Trash

  @doc "Delegates the purge_trash_folder operation to its Ybira submodule."
  defdelegate purge_trash_folder(scope, rkey), to: Trash

  @doc "Delegates the rename_file operation to its Ybira submodule."
  defdelegate rename_file(scope, rkey, new_name), to: Files

  @doc "Delegates the rename_folder operation to its Ybira submodule."
  defdelegate rename_folder(scope, rkey, new_name), to: Folders

  @doc "Delegates the restore_file operation to its Ybira submodule."
  defdelegate restore_file(scope, rkey), to: Trash

  @doc "Delegates the restore_folder operation to its Ybira submodule."
  defdelegate restore_folder(scope, rkey), to: Trash

  @doc "Delegates the storage_stats operation to its Ybira submodule."
  defdelegate storage_stats(scope), to: Storage

  @doc "Delegates the storage_stats_by_kind operation to its Ybira submodule."
  defdelegate storage_stats_by_kind(scope), to: Storage

  @doc "Delegates the storage_stats_by_zone operation to its Ybira submodule."
  defdelegate storage_stats_by_zone(scope), to: Storage

  @doc "Delegates the tirar_file_da_praca operation to its Ybira submodule."
  defdelegate tirar_file_da_praca(scope, rkey), to: Files

  @doc "Delegates the tirar_folder_da_praca operation to its Ybira submodule."
  defdelegate tirar_folder_da_praca(scope, rkey), to: Folders

  @doc "Delegates the trash_stats operation to its Ybira submodule."
  defdelegate trash_stats(scope), to: Trash

  @doc "Delegates the upload operation to its Ybira submodule."
  defdelegate upload(scope, temporary_path, opts \\ []), to: Files

  @doc "Delegates the upload_with_success operation to its Ybira submodule."
  @spec upload_with_success(scope(), path(), opts(), (file() -> term())) ::
          {:ok, file()} | {:error, term()}
  defdelegate upload_with_success(scope, temporary_path, opts, success_callback), to: Files
end
