defmodule Taina.Nhaman.Workers.Backup do
  @moduledoc """
  Scheduled backup for this instance. Oban runs it from its cron configuration
  and delegates to `Taina.Nhaman.Backup.run/1`.

  It is a no-op while backups are disabled. Configure `backup_enabled` and
  `backup_dir` in `taina.conf`.

  Failures return `{:error, _}` so Oban can retry up to `max_attempts`.
  """

  use Oban.Worker,
    queue: :backups,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  alias Taina.Maraca
  alias Taina.Nhaman.Backup

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{} = job) do
    if Backup.enabled?() do
      do_backup(job)
    else
      :ok
    end
  end

  defp do_backup(job) do
    case Backup.run() do
      {:ok, %{archive: path, bytes: bytes}} ->
        Logger.info("Backup concluído", path: path, bytes: bytes)
        :ok = Maraca.record_system_event(:backup_succeeded, %{})
        prune_old_backups()
        :ok

      {:error, reason} = error ->
        Logger.error("Backup falhou", reason: inspect(reason))
        if job.attempt >= job.max_attempts, do: Maraca.record_system_event(:backup_failed, %{})
        error
    end
  end

  defp prune_old_backups do
    case Backup.prune() do
      {:ok, %{deleted: 0}} ->
        :ok

      {:ok, %{deleted: deleted, kept: kept, freed_bytes: freed_bytes}} ->
        Logger.info("Backups antigos removidos",
          deleted: deleted,
          kept: kept,
          freed_bytes: freed_bytes
        )

        :ok

      {:error, reason} ->
        Logger.warning("Falha ao limpar backups antigos", reason: inspect(reason))
        :ok
    end
  end
end
