defmodule Taina.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Taina.Nhaman.Workers.Backup

  require Logger

  @default_backup_schedule "0 4 * * *"

  @impl true
  def start(_type, _args) do
    configure_vips()
    load_lexicons()

    children = [
      TainaWeb.Telemetry,
      Taina.Repo,
      Taina.Ybira.BlobLock,
      Taina.Ybira.UploadAdmissions,
      {Taina.RateLimit, clean_period: to_timeout(minute: 10)},
      {Oban, oban_config()},
      {Phoenix.PubSub, name: Taina.PubSub},
      TainaWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Taina.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc false
  def oban_config do
    oban_config(Application.fetch_env!(:taina, Oban), Application.get_env(:taina, :backup, []))
  end

  @doc false
  def oban_config(oban_opts, backup_opts) when is_list(oban_opts) and is_list(backup_opts) do
    schedule = Keyword.get(backup_opts, :schedule, @default_backup_schedule)

    case Keyword.get(oban_opts, :cron, []) do
      false ->
        oban_opts

      cron_opts when is_list(cron_opts) ->
        crontab = Keyword.get(cron_opts, :crontab, [])

        updated_crontab =
          if Enum.any?(crontab, &backup_cron_entry?/1) do
            crontab
          else
            crontab ++ [{schedule, Backup}]
          end

        Keyword.put(oban_opts, :cron, Keyword.put(cron_opts, :crontab, updated_crontab))
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TainaWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # O registro de lexicons (RFC_006, secao 6): kernel primeiro, produto depois
  # (um `id` repetido no produto sobrescreve o do kernel). Le uma vez no boot e
  # fica em `:persistent_term`, so leitura depois. Um lexicon quebrado vira
  # aviso no log, nunca um boot caido.
  defp load_lexicons do
    {_entries, problems} =
      Ypy.Lexicon.Registry.load([
        Application.app_dir(:taina, "priv/ypy/lexicons"),
        Application.app_dir(:taina, "priv/lexicons")
      ])

    Enum.each(problems, fn {path, reason} ->
      Logger.warning("Lexicon invalido ignorado: #{path} (#{inspect(reason)})")
    end)
  end

  defp configure_vips do
    Vix.Vips.cache_set_max(0)
    Vix.Vips.cache_set_max_mem(0)
  end

  defp backup_cron_entry?({_expr, Backup}), do: true
  defp backup_cron_entry?({_expr, Backup, _opts}), do: true
  defp backup_cron_entry?(_other), do: false
end
