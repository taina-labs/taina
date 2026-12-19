defmodule Taina.Nhaman.Backup do
  @moduledoc """
  Creates and restores local backups for this instance.

  Each archive contains only `db.dump` and files under `storage/`. The database
  dump is a standalone SQLite snapshot created with `VACUUM INTO`. Files under
  `storage/` are committed files; upload staging is excluded.

  Local backups are plaintext and share the same trust boundary as the box.
  Restoring onto a fresh box does not restore the previous `secret_key_base`.
  `Taina.Release.prepare/0` creates a new one on the next boot, so moradores
  must log in again.

  The destination is configured with `config :taina, :backup, dir:`. The archive
  uses OTP's `:erl_tar` and the database snapshot runs while the instance is
  online. Restore replaces the database and storage contents, so the app must be
  stopped first.

  `run/1` is used by `Taina.Nhaman.Workers.Backup` and can also be invoked by
  the CLI.
  """

  alias Oban.Cron.Expression

  @database_dump "db.dump"
  @backup_lock ".taina-backup.lock"
  @default_schedule "0 4 * * *"
  @default_keep_last 7
  @default_max_age_days 0
  @overdue_grace_seconds 3600

  @type archive_info :: %{name: String.t(), at: datetime(), bytes: non_neg_integer()}
  @type datetime :: DateTime.t()
  @type expression :: Expression.t()
  @type opts :: keyword()
  @type prune_plan :: %{keep: [archive_info()], delete: [archive_info()]}
  @type prune_result :: %{deleted: non_neg_integer(), kept: non_neg_integer(), freed_bytes: non_neg_integer()}
  @type status :: %{
          state: status_state(),
          at: datetime() | nil,
          bytes: non_neg_integer() | nil,
          count: non_neg_integer(),
          total_bytes: non_neg_integer(),
          overdue?: boolean(),
          expected_at: datetime() | nil,
          next_at: datetime() | nil,
          schedule: String.t(),
          keep_last: non_neg_integer(),
          max_age_days: non_neg_integer()
        }
  @type status_state :: :ok | :none | :disabled | :not_configured | :unreadable

  @doc "Nome do arquivo de backup para um instante (UTC): `taina-backup-<stamp>.tar.gz`."
  def archive_filename(%DateTime{} = now) do
    stamp = now |> DateTime.truncate(:second) |> Calendar.strftime("%Y%m%dT%H%M%SZ")
    "taina-backup-#{stamp}.tar.gz"
  end

  @doc "O backup agendado está habilitado? (`config :taina, :backup, enabled:`)."
  def enabled?, do: Keyword.get(config(), :enabled, false)

  @doc "Agendamento padrao do backup."
  def default_schedule, do: @default_schedule

  @doc "Quantidade padrao de copias mantidas pela retencao."
  def default_keep_last, do: @default_keep_last

  @doc "Idade maxima padrao dos backups (0 desabilita o limite por idade)."
  def default_max_age_days, do: @default_max_age_days

  @doc "Agendamento cron configurado para o backup."
  def schedule, do: Keyword.get(config(), :schedule, @default_schedule)

  @doc "Quantidade de copias configurada para a retencao (0 = sem limite)."
  def keep_last, do: Keyword.get(config(), :keep_last, @default_keep_last)

  @doc "Idade maxima configurada para os backups em dias (0 = sem limite)."
  def max_age_days, do: Keyword.get(config(), :max_age_days, @default_max_age_days)

  @doc "Valida uma expressao cron para backup agendado, rejeitando `@reboot`."
  @spec parse_schedule(term()) :: {:ok, expression()} | {:error, :invalid_schedule}
  def parse_schedule(expr) when is_binary(expr) do
    case Expression.parse(expr) do
      {:ok, %Expression{reboot?: false} = parsed} -> {:ok, parsed}
      _other -> {:error, :invalid_schedule}
    end
  end

  def parse_schedule(_other), do: {:error, :invalid_schedule}

  @doc "O estado atual do backup e os dados dos arquivos, quando existem."
  @spec status() :: status()
  @spec status(datetime()) :: status()
  def status(now \\ DateTime.utc_now()) do
    enabled = enabled?()
    schedule = schedule()
    keep_last = keep_last()
    max_age_days = max_age_days()
    archives = inspect_archives(Keyword.get(config(), :dir))

    state = status_state(enabled, archives)
    {at, bytes, count, total_bytes} = archive_summary(archives)
    {overdue?, expected_at, next_at} = schedule_summary(enabled, schedule, state, at, now)

    %{
      state: state,
      at: at,
      bytes: bytes,
      count: count,
      total_bytes: total_bytes,
      overdue?: overdue?,
      expected_at: expected_at,
      next_at: next_at,
      schedule: schedule,
      keep_last: keep_last,
      max_age_days: max_age_days
    }
  end

  @doc "Extrai um `.tar.gz` em `dest` (criado se necessário)."
  def extract_archive(archive_path, dest) do
    with :ok <- File.mkdir_p(dest),
         {:ok, names} <- :erl_tar.table(String.to_charlist(archive_path), [:compressed]),
         :ok <- safe_members(names) do
      extract(archive_path, dest)
    end
  end

  @doc """
  O último backup que terminou bem: o `.tar.gz` mais recente no destino
  (`config :taina, :backup, dir:`), lido direto do disco, sem tabela de
  histórico. `run/1` só grava o arquivo no final, então arquivo presente é o
  registro do backup que deu certo (tela "Saúde da comunidade").

  ## Retorno

    * `{:ok, %{at: DateTime, bytes: non_neg_integer}}` - quando e quanto guardou
    * `{:error, :none}` - nenhum backup ainda
    * `{:error, :no_dir}` - destino não configurado
    * `{:error, :unreadable}` - destino configurado mas ilegível agora (USB
      desconectado e afins)
  """
  def last_backup do
    case inspect_archives(Keyword.get(config(), :dir)) do
      {:ok, %{at: at, bytes: bytes}} -> {:ok, %{at: at, bytes: bytes}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp all_files(dir) do
    dir
    |> File.ls!()
    |> Enum.flat_map(fn entry ->
      path = Path.join(dir, entry)
      if File.dir?(path), do: all_files(path), else: [path]
    end)
  end

  defp backup_dir do
    Keyword.get(config(), :dir) ||
      raise "backup sem destino: configure `config :taina, :backup, dir: ...` (ou BACKUP_DIR)"
  end

  defp config, do: Application.get_env(:taina, :backup, [])

  defp archive_stats(archives) do
    latest = Enum.max_by(archives, & &1.at, DateTime)

    %{
      at: latest.at,
      bytes: latest.bytes,
      count: length(archives),
      total_bytes: Enum.reduce(archives, 0, fn archive, total -> total + archive.bytes end)
    }
  end

  defp archive_summary({:ok, info}), do: {info.at, info.bytes, info.count, info.total_bytes}
  defp archive_summary(_error), do: {nil, nil, 0, 0}

  defp archives_from_entries(entries, dir) do
    Enum.flat_map(entries, fn name ->
      case parse_archive_filename(name) do
        {:ok, at} -> [%{name: name, at: at, bytes: file_size(Path.join(dir, name))}]
        :error -> []
      end
    end)
  end

  defp inspect_archives(nil), do: {:error, :no_dir}

  defp inspect_archives(dir) do
    case list_archives(dir) do
      {:ok, []} -> {:error, :none}
      {:ok, archives} -> {:ok, archive_stats(archives)}
      {:error, :enoent} -> {:error, :none}
      {:error, _reason} -> {:error, :unreadable}
    end
  end

  defp list_archives(dir) do
    # The directory is configured by the operator.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.ls(dir) do
      {:ok, entries} -> {:ok, archives_from_entries(entries, dir)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp schedule_summary(false, _schedule, _state, _at, _now), do: {false, nil, nil}

  defp schedule_summary(true, schedule, state, at, now) do
    case parse_schedule(schedule) do
      {:ok, expr} ->
        {overdue?, expected_at} = overdue_summary(expr, state, at, now)
        {overdue?, expected_at, next_scheduled_at(expr, now)}

      {:error, :invalid_schedule} ->
        {false, nil, nil}
    end
  end

  defp next_scheduled_at(expr, now) do
    case Expression.next_at(expr, now) do
      %DateTime{} = next_at -> next_at
      _other -> nil
    end
  end

  defp overdue_summary(_expr, _state, nil, _now), do: {false, nil}

  defp overdue_summary(expr, :ok, at, now) do
    cutoff = DateTime.shift(now, second: -@overdue_grace_seconds)
    expected_at = Expression.last_at(expr, cutoff)
    {DateTime.before?(at, expected_at), expected_at}
  end

  defp overdue_summary(_expr, _state, _at, _now), do: {false, nil}

  defp status_state(false, _archives), do: :disabled
  defp status_state(true, {:error, :no_dir}), do: :not_configured
  defp status_state(true, {:error, :none}), do: :none
  defp status_state(true, {:error, :unreadable}), do: :unreadable
  defp status_state(true, {:ok, _info}), do: :ok

  defp age_cutoff(_now, 0), do: nil
  defp age_cutoff(now, days) when days > 0, do: DateTime.shift(now, day: -days)

  defp atomic_rename(temporary_path, archive_path) do
    # Both paths are inside the configured backup directory.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.rename(temporary_path, archive_path) do
      :ok -> :ok
      {:error, reason} -> {:error, {:rename_failed, reason}}
    end
  end

  defp prune_dir(dir, opts) do
    # The directory is configured by the operator.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.ls(dir) do
      {:ok, _entries} -> with_backup_lock(dir, fn -> prune_locked(dir, opts) end)
      {:error, :enoent} -> {:ok, %{deleted: 0, kept: 0, freed_bytes: 0}}
      {:error, _reason} -> {:error, :unreadable}
    end
  end

  defp prune_locked(dir, opts) do
    case list_archives(dir) do
      {:ok, archives} ->
        %{keep: keep, delete: removable} = plan_prune(archives, opts)

        case remove_archives(dir, removable) do
          {:ok, freed_bytes} ->
            {:ok, %{deleted: length(removable), kept: length(keep), freed_bytes: freed_bytes}}

          {:error, reason} ->
            {:error, {:prune_failed, reason}}
        end

      {:error, :enoent} ->
        {:ok, %{deleted: 0, kept: 0, freed_bytes: 0}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp remove_archives(dir, archives) do
    Enum.reduce_while(archives, {:ok, 0}, fn archive, {:ok, freed_bytes} ->
      case remove_archive(dir, archive.name) do
        :ok -> {:cont, {:ok, freed_bytes + archive.bytes}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp remove_archive(dir, name) do
    path = Path.join(dir, name)

    # The name came from parsing a valid backup filename inside the configured dir.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp rm_if_exists_quiet(path) do
    # The path is inside the configured backup directory or a server-created workdir.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp within_age?(_at, nil), do: true
  defp within_age?(at, cutoff), do: not DateTime.before?(at, cutoff)

  defp within_count?(_rank, 0), do: true
  defp within_count?(rank, keep_last), do: rank <= keep_last

  defp extract(archive_path, dest) do
    case :erl_tar.extract(String.to_charlist(archive_path), [
           :compressed,
           {:cwd, String.to_charlist(dest)}
         ]) do
      :ok -> :ok
      {:error, reason} -> {:error, {:extract_failed, reason}}
    end
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  defp int(part), do: String.to_integer(part)

  @doc """
  Creates a `.tar.gz` with `db.dump` and files from `storage_root` under
  `storage/`. Empty directories are not included.
  """
  def package_archive(archive_path, dump_path, storage_root) do
    entries =
      [{String.to_charlist(@database_dump), String.to_charlist(dump_path)} | storage_entries(storage_root)]

    case :erl_tar.create(String.to_charlist(archive_path), entries, [:compressed]) do
      :ok -> :ok
      {:error, reason} -> {:error, {:archive_failed, reason}}
    end
  end

  @doc """
  Extrai o instante (UTC) codado no nome de arquivo gerado por `archive_filename/1`.

  Lê "quando foi o último backup" direto do destino, sem banco de dados de
  histórico: `last_backup/0` lista o diretório e decodifica os nomes.
  """
  def parse_archive_filename("taina-backup-" <> rest) do
    with [stamp, "tar.gz"] <- String.split(rest, ".", parts: 2),
         {:ok, datetime} <- stamp_to_datetime(stamp) do
      {:ok, datetime}
    else
      _ -> :error
    end
  end

  def parse_archive_filename(_other), do: :error

  @doc """
  Restaura a instância a partir de um `.tar.gz` gerado por `run/1`.

  **Destrutivo:** o arquivo do banco é substituído pelo snapshot arquivado e o
  `storage_root` recebe a árvore arquivada. Como a instância mantém o banco
  aberto, o restore é operação de drill/recuperação com o app da caixa parado.

  Opções: `:storage_root`, `:database_path` (mesmos defaults de `run/1`).
  """
  def restore(archive_path, opts \\ []) do
    storage_root = Keyword.get(opts, :storage_root, storage_root())
    db_path = Keyword.get(opts, :database_path) || repo_db_path()
    workdir = temporary_workdir()

    try do
      with :ok <- extract_archive(archive_path, workdir),
           :ok <- validate_restore_contents(workdir),
           :ok <- restore_db(Path.join(workdir, @database_dump), db_path),
           :ok <- restore_storage(Path.join(workdir, "storage"), storage_root) do
        {:ok, :restored}
      end
    after
      File.rm_rf(workdir)
    end
  end

  @doc """
  Coloca a árvore de storage extraída em `storage_root`, substituindo o conteúdo
  anterior. `rm_rf` antes do `cp_r` garante reposição limpa (sem `storage_root`
  preexistente, `cp_r` copia a origem *como* o destino - semântica de merge
  total que queremos num restore).
  """
  def restore_storage(extracted_storage, storage_root) do
    if File.dir?(extracted_storage) do
      replace_storage(extracted_storage, storage_root)
    else
      # Backup sem nenhum arquivo no storage - nada a repor.
      :ok
    end
  end

  @doc """
  Decide quais arquivos de backup manter e quais remover segundo `keep_last` e
  `max_age_days`. Funcao pura: sempre preserva ao menos a copia mais recente.
  """
  @spec plan_prune([archive_info()], opts()) :: prune_plan()
  def plan_prune([], _opts), do: %{keep: [], delete: []}

  def plan_prune(archives, opts) when is_list(archives) do
    keep_last = Keyword.get(opts, :keep_last, keep_last())
    max_age_days = Keyword.get(opts, :max_age_days, max_age_days())
    now = Keyword.get(opts, :now, DateTime.utc_now())

    [newest | rest] = Enum.sort_by(archives, & &1.at, {:desc, DateTime})
    cutoff = age_cutoff(now, max_age_days)

    {kept_rest, deleted} =
      rest
      |> Enum.with_index(2)
      |> Enum.split_with(fn {archive, rank} ->
        within_count?(rank, keep_last) and within_age?(archive.at, cutoff)
      end)

    %{
      keep: [newest | for({archive, _rank} <- kept_rest, do: archive)],
      delete: for({archive, _rank} <- deleted, do: archive)
    }
  end

  @doc """
  Remove backups antigos no diretorio configurado segundo a politica de
  retencao (`keep_last` e `max_age_days`). Sempre preserva a copia mais
  recente e ignora arquivos que nao seguem `taina-backup-<stamp>.tar.gz`.
  """
  @spec prune(opts()) :: {:ok, prune_result()} | {:error, term()}
  def prune(opts \\ []) do
    case Keyword.get(opts, :dir) || Keyword.get(config(), :dir) do
      nil -> {:error, :no_dir}
      dir -> prune_dir(dir, opts)
    end
  end

  @doc """
  Roda um backup completo. Opções (todas com default sensato):

    * `:dir` - diretório destino do `.tar.gz` (default: config `:backup, :dir`)
    * `:storage_root` - árvore de arquivos a arquivar (default: config)
    * `:database_path` - arquivo SQLite a copiar (default: config do Repo)
    * `:now` - `DateTime` para o nome do arquivo

  Retorna `{:ok, %{archive: path, bytes: n}}` ou `{:error, reason}`.
  """
  def run(opts \\ []) do
    dir = Keyword.get(opts, :dir) || backup_dir()
    storage_root = Keyword.get(opts, :storage_root, storage_root())
    db_path = Keyword.get(opts, :database_path) || repo_db_path()

    archive_name =
      opts
      |> Keyword.get(:now, DateTime.utc_now())
      |> archive_filename()

    archive_path = Path.join(dir, archive_name)
    temporary_path = Path.join(dir, ".#{archive_name}.#{System.unique_integer([:positive])}.tmp")

    with :ok <- File.mkdir_p(dir) do
      with_backup_lock(dir, fn ->
        workdir = temporary_workdir()

        try do
          with :ok <- File.mkdir_p(workdir),
               dump_path = Path.join(workdir, @database_dump),
               :ok <- snapshot_db(db_path, dump_path),
               :ok <- package_archive(temporary_path, dump_path, storage_root),
               :ok <- atomic_rename(temporary_path, archive_path) do
            {:ok, %{archive: archive_path, bytes: file_size(archive_path)}}
          end
        after
          rm_if_exists_quiet(temporary_path)
          File.rm_rf(workdir)
        end
      end)
    end
  end

  defp with_backup_lock(dir, fun) do
    lock_path = Path.join(dir, @backup_lock)

    # The directory is operator-configured and the lock filename is fixed.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.open(lock_path, [:write, :exclusive]) do
      {:ok, lock} ->
        try do
          fun.()
        after
          File.close(lock)
          remove_backup_lock(lock_path)
        end

      {:error, :eexist} ->
        {:error, :backup_in_progress}

      {:error, reason} ->
        {:error, {:lock_failed, reason}}
    end
  end

  defp remove_backup_lock(lock_path) do
    # The lock path was built from the configured backup directory and fixed filename.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.rm(lock_path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> :logger.warning("could not remove backup lock: ~p", [reason])
    end
  end

  defp open_db(db_path) do
    # Sem :create: o banco desaparecido é erro, não um snapshot vazio.
    case Exqlite.Sqlite3.open(db_path, mode: [:readwrite]) do
      {:ok, conn} ->
        Exqlite.Sqlite3.set_busy_timeout(conn, 5_000)
        {:ok, conn}

      {:error, reason} ->
        {:error, {:sqlite_failed, reason}}
    end
  end

  defp replace_storage(extracted_storage, storage_root) do
    with {:ok, _removed} <- File.rm_rf(storage_root),
         {:ok, _copied} <- File.cp_r(extracted_storage, storage_root) do
      :ok
    else
      {:error, reason, _path} -> {:error, {:storage_restore_failed, reason}}
    end
  end

  defp repo_db_path do
    Application.fetch_env!(:taina, Taina.Repo)[:database] ||
      raise "backup sem banco: Taina.Repo sem :database (passe :database_path)"
  end

  # Substitui o arquivo do banco pelo snapshot. Os siblings -wal/-shm do banco
  # vivo ficam obsoletos depois da troca: apontam para páginas que o snapshot
  # não tem.
  defp restore_db(dump_path, db_path) do
    with :ok <- rm_if_exists(db_path <> "-wal"),
         :ok <- rm_if_exists(db_path <> "-shm"),
         :ok <- rm_if_exists(db_path) do
      File.cp(dump_path, db_path)
    end
  end

  defp rm_if_exists(path) do
    # Paths come from operator configuration or the server-created workdir.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.rm(path) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      {:error, reason} -> {:error, {:sqlite_failed, reason}}
    end
  end

  defp safe_member?(name) do
    not String.starts_with?(name, "/") and ".." not in Path.split(name) and
      (name == @database_dump or String.starts_with?(name, "storage/"))
  end

  defp safe_members(names) do
    members = Enum.map(names, &to_string/1)

    if @database_dump in members and Enum.all?(members, &safe_member?/1), do: :ok, else: {:error, :unsafe_archive}
  end

  defp snapshot_db(db_path, dump_path) do
    with :ok <- rm_if_exists(dump_path),
         {:ok, conn} <- open_db(db_path) do
      try do
        vacuum_into(conn, dump_path)
      after
        Exqlite.Sqlite3.close(conn)
      end
    end
  end

  # O stamp é o `%Y%m%dT%H%M%SZ` de `archive_filename/1`, sempre UTC (sufixo Z).
  defp stamp_to_datetime(stamp) do
    case Regex.run(~r/^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/, stamp) do
      [_, y, mo, d, h, mi, s] ->
        with {:ok, date} <- Date.new(int(y), int(mo), int(d)),
             {:ok, time} <- Time.new(int(h), int(mi), int(s)) do
          DateTime.new(date, time, "Etc/UTC")
        end

      nil ->
        :error
    end
  end

  defp storage_entries(storage_root) do
    if File.dir?(storage_root) do
      storage_root
      |> all_files()
      |> Enum.reject(&staging_file?(&1, storage_root))
      |> Enum.map(fn abs ->
        rel = Path.relative_to(abs, storage_root)
        {String.to_charlist(Path.join("storage", rel)), String.to_charlist(abs)}
      end)
    else
      []
    end
  end

  # Staging belongs to unfinished uploads, not to the committed-file backup.
  # Its rows are reconciled as failed after a restore without the source bytes.
  defp staging_file?(path, storage_root) do
    case path |> Path.relative_to(storage_root) |> Path.split() do
      ["staging" | _rest] -> true
      _other -> false
    end
  end

  defp storage_root, do: Application.fetch_env!(:taina, :storage_root)

  defp temporary_workdir do
    Path.join(System.tmp_dir!(), "taina_backup_#{System.unique_integer([:positive])}")
  end

  defp vacuum_into(conn, dump_path) do
    with {:ok, stmt} <- Exqlite.Sqlite3.prepare(conn, "VACUUM INTO ?"),
         :ok <- Exqlite.Sqlite3.bind(stmt, [dump_path]) do
      case Exqlite.Sqlite3.step(conn, stmt) do
        :done -> :ok
        :busy -> {:error, {:sqlite_failed, :busy}}
        {:error, reason} -> {:error, {:sqlite_failed, reason}}
      end
    end
  end

  defp validate_restore_contents(workdir) do
    if File.regular?(Path.join(workdir, @database_dump)), do: :ok, else: {:error, :missing_database}
  end
end
