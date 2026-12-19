defmodule Taina.ConfigTest do
  # The tests read and write process-wide environment variables and application config.
  use ExUnit.Case, async: false

  alias Taina.Config
  alias Taina.Nhaman.Workers.Backup
  alias Taina.Ybira.Workers.PurgeTrash

  @valid """
  url_scheme = https
  hostname = example.org
  url_port = 443
  bind_ip = 0.0.0.0
  port = 4000
  data_dir = /data
  storage_dir = /storage
  backup_dir = /backups
  backup_enabled = true
  update_check = false
  """

  test "parses typed settings and derives defaults" do
    assert {:ok, entries} = Config.parse(@valid)
    assert entries["port"] == {"4000", 5}
    assert {:ok, settings} = Config.effective(write_config(@valid))
    assert settings.port == 4000
    assert settings.bind_ip == {0, 0, 0, 0}
    assert settings.max_blob_size == 2 * 1024 * 1024 * 1024
    assert settings.max_concurrent_uploads == 10
    assert settings.url_scheme == :https
    assert settings.backup_schedule == "0 4 * * *"
    assert settings.backup_keep_last == 7
    assert settings.backup_max_age_days == 0
  end

  test "rejects unknown and duplicate keys with line numbers" do
    assert {:error, {:unknown_key, "wat", 1}} = Config.parse("wat = nope")
    assert {:error, {:duplicate_key, "port", 2}} = Config.parse("port = 4000\nport = 4001")
  end

  test "rejects invalid typed values" do
    path = write_config(String.replace(@valid, "port = 4000", "port = nope"))
    assert {:error, {:invalid, ^path, {:invalid_value, "port", 5}}} = Config.effective(path)
    assert Config.describe({:invalid_value, "port", 5}) =~ "port on line 5"
  end

  test "parses configured upload limits" do
    text = String.replace(@valid, "port = 4000", "port = 4000\nmax_blob_size = 104857600\nmax_concurrent_uploads = 3")

    assert {:ok, settings} = Config.effective(write_config(text))
    assert settings.max_blob_size == 104_857_600
    assert settings.max_concurrent_uploads == 3
  end

  test "rejects non-positive upload limits" do
    path = write_config(String.replace(@valid, "port = 4000", "port = 4000\nmax_blob_size = 0"))

    assert {:error, {:invalid, ^path, {:invalid_value, "max_blob_size", 6}}} = Config.effective(path)
  end

  test "parses custom backup schedule and retention" do
    text =
      String.replace(
        @valid,
        "backup_enabled = true",
        "backup_enabled = true\nbackup_schedule = 0 */6 * * *\nbackup_keep_last = 0\nbackup_max_age_days = 30"
      )

    assert {:ok, settings} = Config.effective(write_config(text))
    assert settings.backup_schedule == "0 */6 * * *"
    assert settings.backup_keep_last == 0
    assert settings.backup_max_age_days == 30

    weekly = String.replace(text, "backup_schedule = 0 */6 * * *", "backup_schedule = 0 2 * * 0")
    assert {:ok, weekly_settings} = Config.effective(write_config(weekly))
    assert weekly_settings.backup_schedule == "0 2 * * 0"
  end

  test "rejects invalid backup schedules with line numbers" do
    path =
      @valid
      |> String.replace("update_check = false", "backup_schedule = not a cron\nupdate_check = false")
      |> write_config()

    assert {:error, {:invalid, ^path, {:invalid_value, "backup_schedule", 10}}} = Config.effective(path)

    reboot_path =
      @valid
      |> String.replace("update_check = false", "backup_schedule = @reboot\nupdate_check = false")
      |> write_config()

    assert {:error, {:invalid, ^reboot_path, {:invalid_value, "backup_schedule", 10}}} =
             Config.effective(reboot_path)
  end

  test "rejects negative backup retention with line numbers" do
    keep_last_path =
      @valid
      |> String.replace("update_check = false", "backup_keep_last = -1\nupdate_check = false")
      |> write_config()

    assert {:error, {:invalid, ^keep_last_path, {:invalid_value, "backup_keep_last", 10}}} =
             Config.effective(keep_last_path)

    max_age_path =
      @valid
      |> String.replace("update_check = false", "backup_max_age_days = -1\nupdate_check = false")
      |> write_config()

    assert {:error, {:invalid, ^max_age_path, {:invalid_value, "backup_max_age_days", 10}}} =
             Config.effective(max_age_path)
  end

  test "loads the release settings under the taina application" do
    path = write_config(@valid)
    System.put_env("TAINA_CONFIG_TEST", path)
    on_exit(fn -> System.delete_env("TAINA_CONFIG_TEST") end)

    config = Config.load([], {:system, "TAINA_CONFIG_TEST"})
    taina = Keyword.fetch!(config, :taina)
    settings = Keyword.fetch!(taina, :config)
    upload = Keyword.fetch!(taina, :upload)
    repo = Keyword.fetch!(taina, Taina.Repo)
    endpoint = Keyword.fetch!(taina, TainaWeb.Endpoint)

    assert settings.port == 4000
    assert settings.max_blob_size == 2 * 1024 * 1024 * 1024
    assert Keyword.fetch!(upload, :max_concurrent_uploads) == 10
    assert Keyword.fetch!(repo, :database) == "/data/taina.db"
    assert Keyword.fetch!(repo, :journal_mode) == :wal
    assert Keyword.fetch!(repo, :busy_timeout) == 10_000
    assert Keyword.fetch!(repo, :default_transaction_mode) == :immediate
    assert Keyword.fetch!(taina, :storage_root) == "/storage"
    assert Keyword.fetch!(endpoint, :check_origin) == ["https://example.org"]
  end

  test "endpoint origin includes a non-default public port" do
    path = write_config(String.replace(@valid, "url_port = 443", "url_port = 8443"))
    previous = System.get_env("TAINA_CONFIG_TEST")
    System.put_env("TAINA_CONFIG_TEST", path)

    on_exit(fn ->
      if previous,
        do: System.put_env("TAINA_CONFIG_TEST", previous),
        else: System.delete_env("TAINA_CONFIG_TEST")
    end)

    config = Config.load([], {:system, "TAINA_CONFIG_TEST"})

    endpoint =
      config
      |> Keyword.fetch!(:taina)
      |> Keyword.fetch!(TainaWeb.Endpoint)

    assert Keyword.fetch!(endpoint, :check_origin) == ["https://example.org:8443"]
  end

  test "loads backup schedule and retention settings under the taina application" do
    text =
      String.replace(
        @valid,
        "backup_enabled = true",
        "backup_enabled = true\nbackup_schedule = 0 */6 * * *\nbackup_keep_last = 9\nbackup_max_age_days = 30"
      )

    path = write_config(text)
    System.put_env("TAINA_CONFIG_TEST", path)
    on_exit(fn -> System.delete_env("TAINA_CONFIG_TEST") end)

    config = Config.load([], {:system, "TAINA_CONFIG_TEST"})

    backup =
      config
      |> Keyword.fetch!(:taina)
      |> Keyword.fetch!(:backup)

    assert Keyword.fetch!(backup, :enabled) == true
    assert Keyword.fetch!(backup, :dir) == "/backups"
    assert Keyword.fetch!(backup, :schedule) == "0 */6 * * *"
    assert Keyword.fetch!(backup, :keep_last) == 9
    assert Keyword.fetch!(backup, :max_age_days) == 30
  end

  test "oban config appends the backup cron from backup settings" do
    oban_opts = [cron: [crontab: [{"0 3 * * *", PurgeTrash}]]]

    config = Taina.Application.oban_config(oban_opts, schedule: "0 2 * * *")

    assert Keyword.fetch!(config, :cron) ==
             [
               crontab: [
                 {"0 3 * * *", PurgeTrash},
                 {"0 2 * * *", Backup}
               ]
             ]
  end

  test "oban config uses the default backup schedule and does not duplicate the backup cron" do
    config = Taina.Application.oban_config([cron: [crontab: []]], [])
    assert Keyword.fetch!(config, :cron) == [crontab: [{"0 4 * * *", Backup}]]

    existing =
      Taina.Application.oban_config(
        [cron: [crontab: [{"0 2 * * *", Backup}]]],
        schedule: "0 5 * * *"
      )

    assert Keyword.fetch!(existing, :cron) == [crontab: [{"0 2 * * *", Backup}]]
  end

  test "template contains no secret value" do
    refute Config.template() =~ "SECRET_KEY_BASE"
    assert Config.template() =~ "secret_key_base_file"
  end

  test "template documents backup schedule and retention" do
    template = Config.template()
    assert template =~ "backup_schedule = 0 4 * * *"
    assert template =~ "backup_keep_last = 7"
    assert template =~ "backup_max_age_days = 0"
  end

  defp write_config(text) do
    path = Path.join(System.tmp_dir!(), "taina-config-#{System.unique_integer([:positive])}.conf")
    # This path is generated under the OS temp directory from a fixed prefix and unique integer.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    File.write!(path, text)
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    on_exit(fn -> File.rm(path) end)
    path
  end
end
