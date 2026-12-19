# General application configuration
import Config

# esbuild empacota JS e CSS (imports nativos); sem Tailwind, CSS puro com
# tokens do Penpot (ver assets/css/tokens.css).
config :esbuild,
  version: "0.25.4",
  taina: [
    args: ~W(js/app.js css/app.css --bundle --target=es2022 --outdir=../priv/static/assets --external:/fonts/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

config :taina, Taina.Repo,
  journal_mode: :wal,
  busy_timeout: 10_000,
  default_transaction_mode: :immediate

config :taina, :upload,
  max_blob_size: 2 * 1024 * 1024 * 1024,
  max_concurrent_uploads: 10

# A Nix build points esbuild at a binary already in the store instead of
# letting the hex package download one at build time (the sandbox has no
# network). esbuild 0.10 reads this from the app env, not from the env var
# directly. Unset everywhere else, so local dev keeps the download.
if path = System.get_env("ESBUILD_BINARY_PATH") do
  config :esbuild, path: path
end

# Configures Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata:
    [:request_id, :path, :file_id, :reason, :errors, :bytes, :event_type, :event_id] ++
      [
        :blob_cid,
        :failed,
        :terminal_staging_cleaned,
        :orphan_files_cleaned,
        :cleanup_errors,
        :deleted,
        :kept,
        :freed_bytes
      ]

# Configure Phoenix to use the native JSON library
config :phoenix, :json_library, JSON

# Background jobs.
#   - PurgeTrash apaga de vez os arquivos na lixeira há mais de 30 dias (03:00).
#   - BlobGc processa a fila do GC diferido de blobs (hora em hora): apaga do
#     disco o CID que nenhum arquivo referencia mais; a fila nasce no expurgo
#     da lixeira, com uma hora de graça para a dedup (ver Taina.Ybira.BlobGc).
#   - Backup faz snapshot do SQLite (VACUUM INTO) + arquivo do storage. O
#     horario vem de `config :taina, :backup, :schedule` (padrao `0 4 * * *`)
#     e Taina.Nhaman.Workers.Backup entra no cron no boot (ver Taina.Application).
#     É no-op até habilitar `config :taina, :backup, enabled: true`
#     (ver Taina.Nhaman.Backup).
# O engine `Lite` e o do SQLite (fila e eleicao de lider nao dependem de
# recursos do Postgres como advisory lock e LISTEN/NOTIFY).
config :taina, Oban,
  engine: Oban.Engines.Lite,
  repo: Taina.Repo,
  queues: [default: 1, uploads_small: 2, uploads_large: 1, renditions: 1, backups: 1],
  lifeline: [rescue_after: {1, :hour}],
  pruner: [max_age: {7, :day}],
  cron: [
    crontab: [
      {"0 3 * * *", Taina.Ybira.Workers.PurgeTrash},
      {"0 * * * *", Taina.Ybira.Workers.BlobGc},
      {"15 * * * *", Taina.Ybira.Workers.UploadMaintenance}
    ]
  ]

# Configures the endpoint
config :taina, TainaWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: TainaWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Taina.PubSub,
  live_view: [signing_salt: "rV2D3nM4"]

# UI pt-BR primeiro (RFC 002); outros idiomas entram como .po quando houver demanda.
config :taina, TainaWeb.Gettext, default_locale: "pt_BR"

# Backup desabilitado por padrao (a tarefa agendada vira no-op). O instalador /
# admin configura `backup_enabled`, o destino, o agendamento e a retencao em
# `taina.conf`.
config :taina, :backup,
  enabled: false,
  schedule: "0 4 * * *",
  keep_last: 7,
  max_age_days: 0

# Verificacao de atualizacao desligada por padrao (soberana, RFC_003 D6): a
# caixa nao conversa com a internet por conta propria. Quem opera configura
# `update_check` em `taina.conf` (ver Taina.Nhaman.Update).
config :taina, :update_check, enabled: false

config :taina,
  ecto_repos: [Taina.Repo],
  generators: [timestamp_type: :utc_datetime]

import_config "#{config_env()}.exs"
