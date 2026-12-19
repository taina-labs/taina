defmodule Taina.Nhaman.BackupTest do
  # These tests change application-wide config and create temporary filesystem state.
  use Taina.DataCase, async: false

  alias Oban.Cron.Expression
  alias Taina.Nhaman.Backup
  alias Taina.Nhaman.Workers.Backup, as: BackupWorker

  describe "pure builders" do
    test "archive_filename/1 stamps UTC seconds" do
      {:ok, dt, 0} = DateTime.from_iso8601("2026-06-10T13:05:09Z")
      assert Backup.archive_filename(dt) == "taina-backup-20260610T130509Z.tar.gz"
    end
  end

  describe "storage archive round-trip" do
    test "package, extract and restore put files back byte-for-byte" do
      storage = temporary_directory()
      nested = Path.join(storage, "tekoaA/files/2026/06")
      File.mkdir_p!(nested)
      File.write!(Path.join(nested, "x.txt"), "hello")
      File.write!(Path.join(storage, "root.txt"), "top")

      dump = Path.join(temporary_directory(), "db.dump")
      File.write!(dump, "FAKE DUMP")

      archive = Path.join(temporary_directory(), "backup.tar.gz")
      assert :ok = Backup.package_archive(archive, dump, storage)
      assert File.exists?(archive)
      assert {:ok, members} = :erl_tar.table(String.to_charlist(archive), [:compressed])
      member_names = Enum.map(members, &to_string/1)

      assert Enum.sort(member_names) ==
               ["db.dump", "storage/root.txt", "storage/tekoaA/files/2026/06/x.txt"]

      refute "secret_key_base" in member_names

      extracted = temporary_directory()
      assert :ok = Backup.extract_archive(archive, extracted)
      assert File.read!(Path.join(extracted, "db.dump")) == "FAKE DUMP"
      assert File.read!(Path.join(extracted, "storage/tekoaA/files/2026/06/x.txt")) == "hello"
      assert File.read!(Path.join(extracted, "storage/root.txt")) == "top"

      dest = Path.join(temporary_directory(), "restored")
      assert :ok = Backup.restore_storage(Path.join(extracted, "storage"), dest)
      assert File.read!(Path.join(dest, "tekoaA/files/2026/06/x.txt")) == "hello"
      assert File.read!(Path.join(dest, "root.txt")) == "top"
    end

    test "package excludes upload staging and keeps committed files" do
      storage = temporary_directory()
      staging = Path.join(storage, "staging/uploads")
      File.mkdir_p!(staging)
      File.write!(Path.join(staging, "pending.part"), "unfinished")
      File.write!(Path.join(staging, "queued.bin"), "queued")
      File.write!(Path.join(storage, "committed.txt"), "committed")

      dump = Path.join(temporary_directory(), "db.dump")
      File.write!(dump, "D")
      archive = Path.join(temporary_directory(), "backup.tar.gz")

      assert :ok = Backup.package_archive(archive, dump, storage)
      extracted = temporary_directory()
      assert :ok = Backup.extract_archive(archive, extracted)
      assert File.read!(Path.join(extracted, "storage/committed.txt")) == "committed"
      refute File.exists?(Path.join(extracted, "storage/staging"))
    end

    test "backup excludes secret_key_base and restore works without it" do
      root = temporary_directory()
      storage = Path.join(root, "storage")
      File.mkdir_p!(storage)
      File.write!(Path.join(storage, "file.txt"), "new")
      dump = Path.join(root, "db.dump")
      File.write!(dump, "new-db")
      archive = Path.join(root, "backup.tar.gz")
      db = Path.join(root, "taina.db")
      restored_storage = Path.join(root, "restored-storage")
      File.write!(db, "old-db")
      File.mkdir_p!(restored_storage)
      File.write!(Path.join(restored_storage, "old.txt"), "old")

      assert :ok = Backup.package_archive(archive, dump, storage)
      assert {:ok, members} = :erl_tar.table(String.to_charlist(archive), [:compressed])
      member_names = Enum.map(members, &to_string/1)
      assert "db.dump" in member_names
      assert "storage/file.txt" in member_names
      refute "secret_key_base" in member_names

      assert {:ok, :restored} = Backup.restore(archive, storage_root: restored_storage, database_path: db)
      assert File.read!(db) == "new-db"
      assert File.read!(Path.join(restored_storage, "file.txt")) == "new"
      refute File.exists?(Path.join(root, "secret_key_base"))
    end

    test "package handles an absent storage root" do
      root = temporary_directory()
      dump = Path.join(root, "db.dump")
      File.write!(dump, "D")
      archive = Path.join(root, "b.tar.gz")

      assert :ok = Backup.package_archive(archive, dump, Path.join(root, "missing"))

      extracted = temporary_directory()
      assert :ok = Backup.extract_archive(archive, extracted)
      assert File.read!(Path.join(extracted, "db.dump")) == "D"
      refute File.exists?(Path.join(extracted, "storage"))
    end

    test "restore_storage replaces prior contents" do
      src = temporary_directory()
      File.write!(Path.join(src, "keep.txt"), "new")

      dest = temporary_directory()
      File.write!(Path.join(dest, "stale.txt"), "old")

      assert :ok = Backup.restore_storage(src, dest)
      assert File.read!(Path.join(dest, "keep.txt")) == "new"
      refute File.exists?(Path.join(dest, "stale.txt"))
    end

    test "extract_archive rejects archives containing secret_key_base" do
      root = temporary_directory()
      dump = Path.join(root, "db.dump")
      secret = Path.join(root, "secret_key_base")
      archive = Path.join(root, "with-secret.tar.gz")
      File.write!(dump, "D")
      File.write!(secret, "super-secret")

      :ok =
        :erl_tar.create(
          String.to_charlist(archive),
          [
            {~C"db.dump", String.to_charlist(dump)},
            {~C"secret_key_base", String.to_charlist(secret)}
          ],
          [:compressed]
        )

      assert {:error, :unsafe_archive} = Backup.extract_archive(archive, Path.join(root, "out"))
    end
  end

  test "run returns backup_in_progress when the backup lock already exists" do
    root = temporary_directory()
    File.write!(Path.join(root, ".taina-backup.lock"), "locked")

    {:ok, now, 0} = DateTime.from_iso8601("2026-06-10T13:05:09Z")
    archive = Path.join(root, Backup.archive_filename(now))

    assert {:error, :backup_in_progress} =
             Backup.run(
               dir: root,
               storage_root: Path.join(root, "storage"),
               database_path: Path.join(root, "missing.db"),
               now: now
             )

    refute File.exists?(archive)
  end

  describe "last_backup/0 e parse_archive_filename/1" do
    setup do
      original = Application.fetch_env!(:taina, :backup)
      on_exit(fn -> Application.put_env(:taina, :backup, original) end)
      :ok
    end

    test "parse decodifica o stamp que archive_filename/1 codifica" do
      {:ok, dt, 0} = DateTime.from_iso8601("2026-06-10T13:05:09Z")

      assert {:ok, ^dt} = Backup.parse_archive_filename("taina-backup-20260610T130509Z.tar.gz")
      assert Backup.parse_archive_filename(Backup.archive_filename(dt)) == {:ok, dt}
    end

    test "parse rejeita nome que não é do backup" do
      assert :error = Backup.parse_archive_filename("notas.txt")
      assert :error = Backup.parse_archive_filename("taina-backup-semtstamp.tar.gz")
      assert :error = Backup.parse_archive_filename("taina-backup-20261399T999999Z.tar.gz")
    end

    test "sem destino configurado" do
      Application.put_env(:taina, :backup, enabled: false, dir: nil)

      assert {:error, :no_dir} = Backup.last_backup()
    end

    test "destino existente e vazio: nenhum backup ainda" do
      Application.put_env(:taina, :backup, enabled: false, dir: temporary_directory())

      assert {:error, :none} = Backup.last_backup()
    end

    test "o mais recente entre os arquivos do destino, ignorando intrusos" do
      dir = temporary_directory()
      {:ok, recent, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      {:ok, old, 0} = DateTime.from_iso8601("2026-10-01T04:00:00Z")

      File.write!(Path.join(dir, Backup.archive_filename(old)), "antigo")
      File.write!(Path.join(dir, Backup.archive_filename(recent)), "novo recente")
      File.write!(Path.join(dir, "notas-do-pendrive.txt"), "intruso")

      Application.put_env(:taina, :backup, enabled: false, dir: dir)

      assert {:ok, %{at: ^recent, bytes: bytes}} = Backup.last_backup()
      assert bytes == byte_size("novo recente")
    end

    test "destino que nunca existiu é 'nenhum backup'; caminho torto é ilegível" do
      Application.put_env(:taina, :backup, enabled: false, dir: temporary_directory() <> "/nunca_criado")

      assert {:error, :none} = Backup.last_backup()

      # Caminho que existe mas não é diretório: outra falha, não "vazio".
      file = Path.join(temporary_directory(), "arquivo-nao-diretorio")
      # The path is inside a test-owned temporary directory with a fixed filename.
      # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
      File.write!(file, "x")
      Application.put_env(:taina, :backup, enabled: false, dir: file)

      assert {:error, :unreadable} = Backup.last_backup()
    end
  end

  describe "parse_schedule/1" do
    test "aceita uma expressao cron valida" do
      assert {:ok, %Expression{}} = Backup.parse_schedule("0 4 * * *")
    end

    test "rejeita cron invalido e entrada que nao e string" do
      assert {:error, :invalid_schedule} = Backup.parse_schedule("nao e cron")
      assert {:error, :invalid_schedule} = Backup.parse_schedule(nil)
      assert {:error, :invalid_schedule} = Backup.parse_schedule(:"0 4 * * *")
    end

    test "rejeita @reboot" do
      assert {:error, :invalid_schedule} = Backup.parse_schedule("@reboot")
    end
  end

  describe "plan_prune/2" do
    @describetag error_path_exemption:
                   "Pure retention planner over validated archive metadata; invalid config and unreadable directories are tested in ConfigTest and prune/1."

    setup do
      original = Application.fetch_env!(:taina, :backup)
      on_exit(fn -> Application.put_env(:taina, :backup, original) end)
      :ok
    end

    test "keep_last mantem as copias mais recentes e remove as antigas" do
      now = now()
      archives = for days <- 0..9, do: archive(now, days)

      plan =
        Backup.plan_prune(archives,
          now: now,
          keep_last: 7,
          max_age_days: 0
        )

      assert Enum.map(plan.keep, & &1.name) == for(days <- 0..6, do: archive(now, days).name)
      assert Enum.map(plan.delete, & &1.name) == for(days <- 7..9, do: archive(now, days).name)
    end

    test "lista vazia devolve keep e delete vazios" do
      assert Backup.plan_prune([], keep_last: 7, max_age_days: 30) == %{keep: [], delete: []}
    end

    test "keep_last 0 e max_age_days 0 mantem tudo" do
      now = now()
      archives = for days <- 0..9, do: archive(now, days)

      plan =
        Backup.plan_prune(archives,
          now: now,
          keep_last: 0,
          max_age_days: 0
        )

      assert Enum.map(plan.keep, & &1.name) == Enum.map(archives, & &1.name)
      assert plan.delete == []
    end

    test "max_age_days remove antigos mas preserva sempre a copia mais recente" do
      now = now()
      old = archive(now, 60)

      plan =
        Backup.plan_prune([old],
          now: now,
          keep_last: 0,
          max_age_days: 30
        )

      assert plan.keep == [old]
      assert plan.delete == []

      plan =
        Backup.plan_prune([archive(now, 70), old],
          now: now,
          keep_last: 0,
          max_age_days: 30
        )

      assert Enum.map(plan.keep, & &1.name) == [old.name]
      assert Enum.map(plan.delete, & &1.name) == [archive(now, 70).name]
    end

    test "max_age_days mantem as copias dentro do limite e remove as demais" do
      now = now()
      recent = archive(now, 10)
      old = archive(now, 40)
      oldest = archive(now, 50)

      plan =
        Backup.plan_prune([old, archive(now, 0), oldest, recent],
          now: now,
          keep_last: 0,
          max_age_days: 30
        )

      assert Enum.map(plan.keep, & &1.name) == [archive(now, 0).name, recent.name]
      assert Enum.map(plan.delete, & &1.name) == [old.name, oldest.name]
    end

    test "combina keep_last e max_age_days: precisa satisfazer os dois" do
      now = now()
      archives = for days <- 0..8, do: archive(now, days)
      aged = [archive(now, 0), archive(now, 1), archive(now, 40), archive(now, 50)]

      by_count =
        Backup.plan_prune(archives,
          now: now,
          keep_last: 7,
          max_age_days: 30
        )

      assert Enum.map(by_count.keep, & &1.name) == for(days <- 0..6, do: archive(now, days).name)
      assert Enum.map(by_count.delete, & &1.name) == for(days <- 7..8, do: archive(now, days).name)

      by_age =
        Backup.plan_prune(aged,
          now: now,
          keep_last: 7,
          max_age_days: 30
        )

      assert Enum.map(by_age.keep, & &1.name) == for(days <- 0..1, do: archive(now, days).name)
      assert Enum.map(by_age.delete, & &1.name) == for(days <- [40, 50], do: archive(now, days).name)
    end
  end

  describe "prune/1" do
    test "remove antigos e ignora arquivos que nao sao backup" do
      dir = temporary_directory()
      now = now()
      old = write_archive(dir, now, 10, "velho")
      new = write_archive(dir, now, 0, "novo")
      File.write!(Path.join(dir, "README.txt"), "leia")
      File.write!(Path.join(dir, "notas.lock"), "lock")
      File.write!(Path.join(dir, ".resto.tmp"), "tmp")

      assert {:ok, %{deleted: 1, kept: 1, freed_bytes: freed}} =
               Backup.prune(dir: dir, keep_last: 1, max_age_days: 0)

      assert freed == old.bytes
      refute File.exists?(Path.join(dir, old.name))
      assert File.exists?(Path.join(dir, new.name))
      assert File.exists?(Path.join(dir, "README.txt"))
      assert File.exists?(Path.join(dir, "notas.lock"))
      assert File.exists?(Path.join(dir, ".resto.tmp"))
    end

    test "diretorio inexistente devolve zero e nao cria o destino" do
      missing = Path.join(temporary_directory(), "nunca-criado")

      assert {:ok, %{deleted: 0, kept: 0, freed_bytes: 0}} = Backup.prune(dir: missing)
      refute File.exists?(missing)
    end

    test "respeita o lock de backup em andamento" do
      dir = temporary_directory()
      File.write!(Path.join(dir, ".taina-backup.lock"), "locked")

      assert {:error, :backup_in_progress} = Backup.prune(dir: dir)
    end
  end

  describe "run/1" do
    test "grava o arquivo de forma atomica e nao remove backups antigos" do
      dir = temporary_directory()
      storage = temporary_directory()
      File.write!(Path.join(storage, "file.txt"), "arquivo")
      db = sqlite_database(Path.join(temporary_directory(), "taina.db"))
      old = write_archive(dir, now(), 5, "antigo")
      {:ok, at, 0} = DateTime.from_iso8601("2026-06-10T13:05:09Z")

      assert {:ok, %{archive: archive, bytes: bytes}} =
               Backup.run(dir: dir, storage_root: storage, database_path: db, now: at)

      assert Path.basename(archive) == Backup.archive_filename(at)
      assert bytes == File.stat!(archive).size
      assert File.exists?(Path.join(dir, old.name))
      refute Enum.any?(File.ls!(dir), &String.ends_with?(&1, ".tmp"))
      refute File.exists?(Path.join(dir, ".taina-backup.lock"))
    end
  end

  describe "status/0" do
    setup do
      original = Application.fetch_env!(:taina, :backup)
      on_exit(fn -> Application.put_env(:taina, :backup, original) end)
      :ok
    end

    test "disabled takes precedence and preserves an existing backup" do
      dir = temporary_directory()
      {:ok, at, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T04:30:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(at)), "archive")
      Application.put_env(:taina, :backup, enabled: false, dir: dir)

      assert Backup.status(now) == %{
               state: :disabled,
               at: at,
               bytes: byte_size("archive"),
               count: 1,
               total_bytes: byte_size("archive"),
               overdue?: false,
               expected_at: nil,
               next_at: nil,
               schedule: Backup.default_schedule(),
               keep_last: Backup.default_keep_last(),
               max_age_days: Backup.default_max_age_days()
             }
    end

    test "enabled with no destination is not configured" do
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T01:00:00Z")
      Application.put_env(:taina, :backup, enabled: true, dir: nil)

      assert Backup.status(now) == %{
               state: :not_configured,
               at: nil,
               bytes: nil,
               count: 0,
               total_bytes: 0,
               overdue?: false,
               expected_at: nil,
               next_at: next_at(now),
               schedule: Backup.default_schedule(),
               keep_last: Backup.default_keep_last(),
               max_age_days: Backup.default_max_age_days()
             }
    end

    test "enabled with an empty destination has no backup but still schedules" do
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T01:00:00Z")
      Application.put_env(:taina, :backup, enabled: true, dir: temporary_directory())

      assert Backup.status(now) == %{
               state: :none,
               at: nil,
               bytes: nil,
               count: 0,
               total_bytes: 0,
               overdue?: false,
               expected_at: nil,
               next_at: next_at(now),
               schedule: Backup.default_schedule(),
               keep_last: Backup.default_keep_last(),
               max_age_days: Backup.default_max_age_days()
             }
    end

    test "enabled with an unreadable destination reports unreadable" do
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T01:00:00Z")
      file = Path.join(temporary_directory(), "not-a-directory")
      # The path is inside a test-owned temporary directory with a fixed filename.
      # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
      File.write!(file, "x")
      Application.put_env(:taina, :backup, enabled: true, dir: file)

      assert Backup.status(now) == %{
               state: :unreadable,
               at: nil,
               bytes: nil,
               count: 0,
               total_bytes: 0,
               overdue?: false,
               expected_at: nil,
               next_at: next_at(now),
               schedule: Backup.default_schedule(),
               keep_last: Backup.default_keep_last(),
               max_age_days: Backup.default_max_age_days()
             }
    end

    test "enabled with an archive reports its date, size and schedule state" do
      dir = temporary_directory()
      {:ok, at, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T04:30:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(at)), "archive")
      Application.put_env(:taina, :backup, enabled: true, dir: dir)

      assert Backup.status(now) == %{
               state: :ok,
               at: at,
               bytes: byte_size("archive"),
               count: 1,
               total_bytes: byte_size("archive"),
               overdue?: false,
               expected_at: expected_at(now),
               next_at: next_at(now),
               schedule: Backup.default_schedule(),
               keep_last: Backup.default_keep_last(),
               max_age_days: Backup.default_max_age_days()
             }
    end
  end

  describe "status/1" do
    setup do
      original = Application.fetch_env!(:taina, :backup)
      on_exit(fn -> Application.put_env(:taina, :backup, original) end)
      :ok
    end

    test "nao marca atraso dentro da janela de 1 hora" do
      dir = temporary_directory()
      {:ok, at, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T04:30:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(at)), "archive")
      Application.put_env(:taina, :backup, enabled: true, dir: dir)

      status = Backup.status(now)

      refute status.overdue?
      assert status.expected_at == expected_at(now)
    end

    test "marca atraso depois da janela de 1 hora" do
      dir = temporary_directory()
      {:ok, at, 0} = DateTime.from_iso8601("2026-10-03T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T05:01:00Z")
      {:ok, expected, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(at)), "archive")
      Application.put_env(:taina, :backup, enabled: true, dir: dir)

      status = Backup.status(now)

      assert status.overdue?
      assert status.expected_at == expected
    end

    test "nunca marca atraso quando o backup esta desabilitado" do
      dir = temporary_directory()
      {:ok, at, 0} = DateTime.from_iso8601("2026-10-01T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T12:00:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(at)), "archive")
      Application.put_env(:taina, :backup, enabled: false, dir: dir)

      status = Backup.status(now)

      refute status.overdue?
      assert is_nil(status.expected_at)
      assert is_nil(status.next_at)
    end

    test "calcula o proximo backup mesmo sem nenhuma copia" do
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T01:00:00Z")
      Application.put_env(:taina, :backup, enabled: true, dir: temporary_directory())

      status = Backup.status(now)

      assert status.state == :none
      assert status.next_at == next_at(now)
    end

    test "conta copias e soma bytes de todos os arquivos" do
      dir = temporary_directory()
      {:ok, recent, 0} = DateTime.from_iso8601("2026-10-04T04:00:00Z")
      {:ok, old, 0} = DateTime.from_iso8601("2026-10-03T04:00:00Z")
      {:ok, now, 0} = DateTime.from_iso8601("2026-10-04T04:30:00Z")
      File.write!(Path.join(dir, Backup.archive_filename(recent)), "abc")
      File.write!(Path.join(dir, Backup.archive_filename(old)), "de")
      File.write!(Path.join(dir, "README.txt"), "ignorado")
      Application.put_env(:taina, :backup, enabled: true, dir: dir, keep_last: 5, max_age_days: 30)

      status = Backup.status(now)

      assert status.count == 2
      assert status.total_bytes == 5
      assert status.at == recent
      assert status.bytes == 3
      assert status.keep_last == 5
      assert status.max_age_days == 30
    end

    test "returns :not_configured when backup dir is missing" do
      Application.put_env(:taina, :backup, enabled: true, dir: nil)

      status = Backup.status(now())

      assert status.state == :not_configured
      refute status.overdue?
      assert status.count == 0
      assert status.total_bytes == 0
    end
  end

  describe "scheduled worker" do
    setup do
      original_backup = Application.fetch_env!(:taina, :backup)
      original_storage = Application.fetch_env!(:taina, :storage_root)
      original_repo = Application.fetch_env!(:taina, Taina.Repo)

      on_exit(fn ->
        Application.put_env(:taina, :backup, original_backup)
        Application.put_env(:taina, :storage_root, original_storage)
        Application.put_env(:taina, Taina.Repo, original_repo)
      end)

      :ok
    end

    test "is a no-op while backup is disabled (the default)" do
      refute Backup.enabled?()
      assert :ok = BackupWorker.perform(%Oban.Job{args: %{}})
    end

    test "enabled runs a backup and prunes old copies beyond keep_last" do
      dir = temporary_directory()
      storage = temporary_directory()
      File.write!(Path.join(storage, "file.txt"), "arquivo")
      db = sqlite_database(Path.join(temporary_directory(), "taina.db"))
      repo_config = Application.fetch_env!(:taina, Taina.Repo)
      Application.put_env(:taina, Taina.Repo, Keyword.put(repo_config, :database, db))
      Application.put_env(:taina, :storage_root, storage)

      Application.put_env(:taina, :backup,
        enabled: true,
        dir: dir,
        schedule: Backup.default_schedule(),
        keep_last: 1,
        max_age_days: 0
      )

      old = write_archive(dir, now(), 3, "antigo")
      older = write_archive(dir, now(), 4, "mais antigo")

      assert :ok = BackupWorker.perform(%Oban.Job{args: %{}, attempt: 1, max_attempts: 3})

      refute File.exists?(Path.join(dir, old.name))
      refute File.exists?(Path.join(dir, older.name))
      assert [_newest] = Path.wildcard(Path.join(dir, "taina-backup-*.tar.gz"))
      refute Enum.any?(File.ls!(dir), &String.ends_with?(&1, ".tmp"))
    end

    test "returns error when backup destination is not a directory" do
      dir = temporary_directory()
      File.write!(Path.join(dir, "not-a-dir"), "content")

      Application.put_env(:taina, :backup, enabled: true, dir: Path.join(dir, "not-a-dir"))

      assert {:error, _reason} =
               BackupWorker.perform(%Oban.Job{args: %{}, attempt: 1, max_attempts: 3})
    end
  end

  defp archive(now, days_ago, bytes \\ 1) do
    at = DateTime.shift(now, day: -days_ago)
    %{name: Backup.archive_filename(at), at: at, bytes: bytes}
  end

  defp expected_at(now) do
    {:ok, expr} = Backup.parse_schedule(Backup.default_schedule())
    Expression.last_at(expr, DateTime.shift(now, hour: -1))
  end

  defp next_at(now) do
    {:ok, expr} = Backup.parse_schedule(Backup.default_schedule())
    Expression.next_at(expr, now)
  end

  defp now do
    DateTime.truncate(DateTime.utc_now(), :second)
  end

  defp sqlite_database(path) do
    {:ok, conn} = Exqlite.Sqlite3.open(path)
    :ok = Exqlite.Sqlite3.execute(conn, "CREATE TABLE sample (id INTEGER PRIMARY KEY, name TEXT)")
    :ok = Exqlite.Sqlite3.execute(conn, "INSERT INTO sample (name) VALUES ('x')")
    :ok = Exqlite.Sqlite3.close(conn)
    path
  end

  defp temporary_directory do
    dir = Path.join(System.tmp_dir!(), "taina_backup_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp write_archive(dir, now, days_ago, content) do
    at = DateTime.shift(now, day: -days_ago)
    name = Backup.archive_filename(at)
    File.write!(Path.join(dir, name), content)
    %{name: name, at: at, bytes: byte_size(content)}
  end
end
