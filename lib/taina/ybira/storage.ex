defmodule Taina.Ybira.Storage do
  @moduledoc false
  import Ecto.Query

  alias Taina.Blobs
  alias Taina.Repo
  alias Taina.Ybira.BlobGc
  alias Taina.Ybira.BlobLock
  alias Taina.Ybira.Files
  alias Ypy.BlobStore.Disk
  alias Ypy.Maraca.Tekoa
  alias Ypy.Scope
  alias Ypy.Ybira.File

  require Logger

  @purge_insert_batch_size 200
  @job_pending_states ~W(available executing retryable)

  def blob_path(%File{} = file) do
    case Disk.open(Blobs.new(), Ypy.Cid.parse(file.blob_cid)) do
      {:ok, path} -> {:ok, path}
      {:error, _reason} -> {:error, :not_found}
    end
  end

  def blob_referenced?(blob_cid) when is_binary(blob_cid) do
    Repo.exists?(from(f in File, where: f.blob_cid == ^blob_cid), skip_tekoa_id: true)
  end

  def check_capacity(%Scope{} = scope, byte_size) do
    Repo.with_scope(scope, fn ->
      {:ok, quota_check(scope.tekoa.id, byte_size)}
    end)
  end

  def count_files(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      {:ok, Repo.aggregate(Files.readable_files_query(scope), :count)}
    end)
  end

  def count_photos(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      count =
        scope
        |> Files.readable_files_query()
        |> where([f], like(f.mime, "image/%"))
        |> Repo.aggregate(:count)

      {:ok, count}
    end)
  end

  def enqueue_blob_gc(blob_cids) when is_list(blob_cids) do
    agora = DateTime.truncate(DateTime.utc_now(), :second)

    entries = blob_cids |> Enum.uniq() |> Enum.map(&%{blob_cid: &1, enqueued_at: agora})

    opts = [
      on_conflict: :nothing,
      conflict_target: :blob_cid,
      skip_tekoa_id: true
    ]

    {:ok, insert_all_in_batches(entries, BlobGc, opts)}
  end

  def insert_all_in_batches(entries, schema, opts) do
    entries
    |> Enum.chunk_every(@purge_insert_batch_size)
    |> insert_batches(schema, opts, 0)
  end

  defp insert_batches([], _schema, _opts, count), do: count

  defp insert_batches([batch | batches], schema, opts, count) do
    {inserted, _} = Repo.insert_all(schema, batch, opts)
    insert_batches(batches, schema, opts, count + inserted)
  end

  def gc_blobs(%DateTime{} = cutoff) do
    rows = Repo.all(from(g in BlobGc, where: g.enqueued_at < ^cutoff), skip_tekoa_id: true)

    placar =
      rows
      |> Enum.map(&gc_blob_row/1)
      |> Enum.frequencies()

    {:ok, %{deleted: Map.get(placar, :deleted, 0), kept: Map.get(placar, :kept, 0)}}
  end

  def max_blob_size, do: Taina.Config.max_blob_size()

  def pending_job_counts do
    %{
      renditions: count_pending_jobs("Taina.Ybira.Workers.Rendition"),
      trash_purge: count_pending_jobs("Taina.Ybira.Workers.PurgeTrash"),
      backups: count_pending_jobs("Taina.Nhaman.Workers.Backup"),
      ingest: count_pending_jobs("Taina.Ybira.Workers.Ingest")
    }
  end

  def storage_stats(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      tekoa = Repo.get!(Tekoa, scope.tekoa.id)
      {:ok, %{used_bytes: tekoa.storage_used_bytes, quota_bytes: tekoa.storage_quota_bytes}}
    end)
  end

  def adjust_storage_used(tekoa_id, delta) do
    Repo.update_all(
      from(t in Tekoa, where: t.id == ^tekoa_id),
      [inc: [storage_used_bytes: delta]],
      skip_tekoa_id: true
    )
  end

  def bytes_per_tekoa(files) do
    files
    |> Enum.group_by(& &1.tekoa_id)
    |> Enum.map(fn {tekoa_id, trashed} ->
      {tekoa_id, trashed |> Enum.map(& &1.tamanho) |> Enum.sum()}
    end)
  end

  defp classify_storage_kinds(rows) do
    Enum.reduce(rows, %{photos: 0, videos: 0, documents: 0, others: 0}, fn {prefix, bytes}, acc ->
      key =
        case prefix do
          "image" -> :photos
          "video" -> :videos
          "application" -> :documents
          "text" -> :documents
          _other -> :others
        end

      Map.update!(acc, key, &(&1 + to_integer(bytes)))
    end)
  end

  defp count_pending_jobs(worker) do
    Repo.aggregate(
      from(j in Oban.Job, where: j.worker == ^worker, where: j.state in ^@job_pending_states),
      :count
    )
  end

  defp drop_blob_gc_row(%BlobGc{} = row), do: Repo.delete!(row, skip_tekoa_id: true)

  defp gc_blob_row(%BlobGc{} = row) do
    BlobLock.run(row.blob_cid, fn -> gc_blob_verdict(row) end)
  end

  defp gc_blob_verdict(%BlobGc{} = row) do
    if blob_referenced?(row.blob_cid) do
      drop_blob_gc_row(row)
      :kept
    else
      case Disk.delete(Blobs.new(), Ypy.Cid.parse(row.blob_cid)) do
        :ok ->
          drop_blob_gc_row(row)
          :deleted

        {:error, :not_found} ->
          drop_blob_gc_row(row)
          :deleted

        {:error, reason} ->
          Logger.warning("BlobGc: falha ao remover blob do disco, fila fica para a próxima rodada",
            reason: "#{row.blob_cid} #{inspect(reason)}"
          )

          :kept
      end
    end
  end

  def storage_stats_by_kind(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      rows =
        scope
        |> Files.readable_files_query()
        |> group_by(
          [f],
          fragment(
            "CASE WHEN instr(?, '/') = 0 THEN ? ELSE substr(?, 1, instr(?, '/') - 1) END",
            f.mime,
            f.mime,
            f.mime,
            f.mime
          )
        )
        |> select(
          [f],
          {fragment(
             "CASE WHEN instr(?, '/') = 0 THEN ? ELSE substr(?, 1, instr(?, '/') - 1) END",
             f.mime,
             f.mime,
             f.mime,
             f.mime
           ), sum(f.tamanho)}
        )
        # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
        |> Repo.all()

      {:ok, classify_storage_kinds(rows)}
    end)
  end

  def storage_stats_by_zone(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      live =
        from(f in File,
          where: f.tekoa_id == ^scope.tekoa.id and is_nil(f.apagado_em),
          group_by: f.zona,
          select: {f.zona, sum(f.tamanho)}
        )
        # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
        |> Repo.all()
        |> Map.new(fn {zona, bytes} -> {zona, to_integer(bytes)} end)

      lixeira =
        from(f in File,
          where: f.tekoa_id == ^scope.tekoa.id and not is_nil(f.apagado_em),
          select: sum(f.tamanho)
        )
        |> Repo.one()
        |> to_integer()

      {:ok, %{casa: Map.get(live, :casa, 0), praca: Map.get(live, :praca, 0), lixeira: lixeira}}
    end)
  end

  def to_integer(nil), do: 0

  def to_integer(%Decimal{} = bytes), do: Decimal.to_integer(bytes)

  def to_integer(bytes) when is_integer(bytes), do: bytes

  def quota_check(tekoa_id, byte_size) do
    tekoa = Repo.get!(Tekoa, tekoa_id)

    cond do
      is_nil(tekoa.storage_quota_bytes) -> :ok
      tekoa.storage_used_bytes + byte_size <= tekoa.storage_quota_bytes -> :ok
      true -> {:error, :storage_quota_exceeded}
    end
  end
end
