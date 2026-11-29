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

  @database_dump "db.dump"
  @backup_lock ".taina-backup.lock"

  @type status :: %{
          state: status_state(),
          at: DateTime.t() | nil,
          bytes: non_neg_integer() | nil
        }
  @type status_state :: :ok | :none | :disabled | :not_configured | :unreadable

  @doc "Nome do arquivo de backup para um instante (UTC): `taina-backup-<stamp>.tar.gz`."
  def archive_filename(%DateTime{} = now) do
    stamp = now |> DateTime.truncate(:second) |> Calendar.strftime("%Y%m%dT%H%M%SZ")
    "taina-backup-#{stamp}.tar.gz"
  end

  @doc "O backup agendado está habilitado? (`config :taina, :backup, enabled:`)."
  def enabled?, do: Keyword.get(config(), :enabled, false)

  @doc "O estado atual do backup e os dados do último arquivo, quando existem."
  @spec status() :: status()
  def status do
    backup = last_backup()

    state =
      case {enabled?(), backup} do
        {false, _backup} -> :disabled
        {true, {:error, :no_dir}} -> :not_configured
        {true, {:error, :none}} -> :none
        {true, {:error, :unreadable}} -> :unreadable
        {true, {:ok, _backup}} -> :ok
      end

    case backup do
      {:ok, %{at: at, bytes: bytes}} -> %{state: state, at: at, bytes: bytes}
      _error -> %{state: state, at: nil, bytes: nil}
    end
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
    case Keyword.get(config(), :dir) do
      nil ->
        {:error, :no_dir}

      dir ->
        case File.ls(dir) do
          {:ok, entries} ->
            latest_archive(entries, dir)

          # Destino nunca criado: instalação nova, não há backups (enoent).
          # Outras falhas (permissão, disco) são ilegíveis agora, não "vazio".
          {:error, :enoent} ->
            {:error, :none}

          {:error, _reason} ->
            {:error, :unreadable}
        end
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
      raise "backup sem destino: configure `config :taina, :backup, dir: …` (ou BACKUP_DIR)"
  end

  defp config, do: Application.get_env(:taina, :backup, [])

  # O mais recente entre os arquivos de backup válidos; nomes estranhos no
  # destino (destino compartilhado) são ignorados, não derrubam a leitura.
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

  defp latest_archive(entries, dir) do
    valid =
      Enum.flat_map(entries, fn name ->
        case parse_archive_filename(name) do
          {:ok, at} -> [{name, at}]
          :error -> []
        end
      end)

    case valid do
      [] ->
        {:error, :none}

      valid ->
        {name, at} = Enum.max_by(valid, fn {_name, at} -> at end)
        {:ok, %{at: at, bytes: file_size(Path.join(dir, name))}}
    end
  end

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
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with :ok <- File.mkdir_p(dir) do
      with_backup_lock(dir, fn ->
        workdir = temporary_workdir()

        try do
          with :ok <- File.mkdir_p(workdir),
               dump_path = Path.join(workdir, @database_dump),
               :ok <- snapshot_db(db_path, dump_path),
               archive_path = Path.join(dir, archive_filename(now)),
               :ok <- package_archive(archive_path, dump_path, storage_root) do
            {:ok, %{archive: archive_path, bytes: file_size(archive_path)}}
          end
        after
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
