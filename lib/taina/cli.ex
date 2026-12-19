defmodule Taina.CLI do
  @moduledoc """
  Verbos de operador dentro do release, chamados via `bin/taina eval`:

      bin/taina eval 'Taina.CLI.main(["doctor"])'
      bin/taina eval 'Taina.CLI.main(["backup", "--out", "/mnt/usb"])'
      bin/taina eval 'Taina.CLI.main(["restore", "/mnt/usb/taina-backup-20261013T040000Z.tar.gz"])'

  O `eval` carrega a aplicação mas não sobe a árvore de supervisão: cada verbo
  sobe só o que precisa (o app do NIF do SQLite), sem endpoint Phoenix e sem
  Oban. O acesso ao banco é SQLite direto via `Exqlite.Sqlite3`, à margem do
  pool do Repo, como `Taina.Nhaman.Backup`.

  ## Restore

  Destrutivo: o arquivo do banco é substituído pelo snapshot arquivado. É
  operação de drill/recuperação com a instância da caixa parada (o mesmo aviso
  de `Taina.Nhaman.Backup.restore/2`).

  ## Código de saída (congelado, o CLI do operador depende dele)

    * `0` - ok
    * `1` - falha de domínio (o verbo rodou e a operação falhou)
    * `2` - erro de uso (sem verbo, verbo desconhecido, flags incompletos)
    * `3` - falha de ambiente (config ausente, banco inacessível)

  ## Núcleo funcional / casca imperativa

  `parse/1` é puro (argv -> comando + opções). `run/1` é a única fronteira de
  IO e devolve o código sem encerrar o processo (é o que os testes exercitam);
  `main/1` encerra o processo com esse código.
  """

  alias Taina.Nhaman.Backup

  defstruct verb: nil, opts: []

  @type exit_code :: 0 | 1 | 2 | 3
  @type t :: %__MODULE__{verb: verb(), opts: keyword()}
  @type text :: String.t()
  @type verb ::
          :backup
          | :backup_prune
          | :restore
          | :doctor
          | :version
          | :config_validate
          | :config_template
          | :reset_password
          | :thumbnails

  @exit_ok 0
  @exit_domain_failure 1
  @exit_usage 2
  @exit_environment 3

  @usage """
  uso: taina <verbo> [opções]

  verbos:
    backup [--out DIR]        faz um backup da instância (.tar.gz) e imprime o caminho
    backup prune [--dir DIR]  remove backups antigos conforme a política de retenção
    restore <arquivo.tar.gz>  restaura um backup; a instância da caixa deve estar parada
    doctor                    diagnóstico da caixa (só leitura, não muda nada)
    version                   imprime a versão do Tainá
    config validate           valida a configuração
    config template [--out PATH]
    account reset-password USERNAME
    thumbnails regenerate
  """

  @doc "Roda o verbo e encerra o processo com o código de saída."
  @spec main([text()]) :: no_return()
  def main(argv), do: System.halt(run(argv))

  @doc """
  Converte `argv` em comando (função pura, sem efeito).

  `{:error, :usage}` para argv vazio, verbo desconhecido ou flags incompletos.
  """
  @spec parse([text()]) :: {:ok, t()} | {:error, :usage}
  def parse(["backup"]), do: {:ok, %__MODULE__{verb: :backup}}
  def parse(["backup", "--out", dir]), do: {:ok, %__MODULE__{verb: :backup, opts: [dir: dir]}}
  def parse(["backup", "prune"]), do: {:ok, %__MODULE__{verb: :backup_prune}}
  def parse(["backup", "prune", "--dir", dir]), do: {:ok, %__MODULE__{verb: :backup_prune, opts: [dir: dir]}}
  def parse(["restore", archive]), do: {:ok, %__MODULE__{verb: :restore, opts: [archive: archive]}}
  def parse(["doctor"]), do: {:ok, %__MODULE__{verb: :doctor}}
  def parse(["version"]), do: {:ok, %__MODULE__{verb: :version}}
  def parse(["config", "validate"]), do: {:ok, %__MODULE__{verb: :config_validate}}
  def parse(["config", "template"]), do: {:ok, %__MODULE__{verb: :config_template}}
  def parse(["config", "template", "--out", path]), do: {:ok, %__MODULE__{verb: :config_template, opts: [out: path]}}

  def parse(["account", "reset-password", username]),
    do: {:ok, %__MODULE__{verb: :reset_password, opts: [username: username]}}

  def parse(["thumbnails", "regenerate"]), do: {:ok, %__MODULE__{verb: :thumbnails}}
  def parse(["thumbnails", "regenerate", "--tekoa", id]), do: {:ok, %__MODULE__{verb: :thumbnails, opts: [tekoa: id]}}
  def parse(_argv), do: {:error, :usage}

  @doc "Reads and confirms a password without accepting argv or environment input."
  def read_password do
    password = prompt_password("Nova senha (minimo 8 caracteres): ")
    confirm = prompt_password("Confirme a senha nova: ")

    password = String.trim_trailing(password, "\n")
    confirm = String.trim_trailing(confirm, "\n")
    if password == confirm and byte_size(password) >= 8, do: {:ok, password}, else: {:error, :invalid_password}
  end

  @doc "Roda o verbo e devolve o código de saída, sem encerrar o processo."
  @spec run([text()]) :: exit_code()
  def run(argv) do
    case parse(argv) do
      {:ok, command} -> dispatch(command)
      {:error, :usage} -> usage()
    end
  end

  # O destino e decisao do CLI (flag ou config): sem o flag, ler a config aqui
  # em vez de depender do raise interno de Backup.run/1, porque config ausente
  # e ambiente quebrado (codigo 3) e nao deve estourar como crash.
  defp backup(opts) do
    case backup_dir(Keyword.get(opts, :dir)) do
      {:ok, dir} ->
        run_backup(dir)

      {:error, :no_dir} ->
        error("backup sem destino: passe --out DIR ou configure `config :taina, :backup, dir:`")
        @exit_environment
    end
  end

  defp backup_prune(opts) do
    case backup_dir(Keyword.get(opts, :dir)) do
      {:ok, dir} ->
        run_backup_prune(dir)

      {:error, :no_dir} ->
        error("backup sem destino: passe --dir DIR ou configure `config :taina, :backup, dir:`")
        @exit_environment
    end
  end

  defp backup_dir(dir) when is_binary(dir), do: {:ok, dir}

  defp backup_dir(nil) do
    case :taina |> Application.get_env(:backup, []) |> Keyword.get(:dir) do
      dir when is_binary(dir) -> {:ok, dir}
      _other -> {:error, :no_dir}
    end
  end

  defp config_template(opts) do
    output = Taina.Config.template()

    case Keyword.get(opts, :out) do
      nil ->
        IO.write(output)
        @exit_ok

      path ->
        # This path is supplied by the local operator through `--out`.
        # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
        case File.write(path, output, [:exclusive]) do
          :ok ->
            IO.puts(path)
            @exit_ok

          {:error, :eexist} ->
            error("arquivo já existe: #{path}")
            @exit_domain_failure

          {:error, reason} ->
            error(inspect(reason))
            @exit_environment
        end
    end
  end

  defp config_validate do
    case Taina.Config.effective() do
      {:ok, settings} ->
        Enum.each(Map.from_struct(settings), fn {key, value} -> IO.puts("#{key} = #{inspect(value)}") end)
        @exit_ok

      {:error, reason} ->
        error(Taina.Config.describe(reason))
        @exit_environment
    end
  end

  defp count_migrations(conn) do
    with {:ok, stmt} <- Exqlite.Sqlite3.prepare(conn, "SELECT version FROM schema_migrations"),
         {:ok, rows} <- Exqlite.Sqlite3.fetch_all(conn, stmt),
         {:ok, available} <- migration_versions() do
      applied = MapSet.new(rows, fn [version] -> version end)
      pending = Enum.count(available, &(not MapSet.member?(applied, &1)))
      {:ok, MapSet.size(applied), pending}
    end
  end

  # Abre o arquivo do banco à margem do pool do Repo (leitura pura; :readonly
  # não cria arquivo) e fecha em seguida: o que interessa é conseguir abrir.
  defp db_reachable?(path) do
    if File.exists?(path) do
      with {:ok, conn} <- open_readonly(path) do
        Exqlite.Sqlite3.close(conn)
        :ok
      end
    else
      {:error, :enoent}
    end
  end

  defp dispatch(%__MODULE__{verb: :backup, opts: opts}), do: backup(opts)
  defp dispatch(%__MODULE__{verb: :backup_prune, opts: opts}), do: backup_prune(opts)
  defp dispatch(%__MODULE__{verb: :restore, opts: opts}), do: restore(opts)
  defp dispatch(%__MODULE__{verb: :doctor}), do: doctor()
  defp dispatch(%__MODULE__{verb: :version}), do: version()
  defp dispatch(%__MODULE__{verb: :config_validate}), do: config_validate()
  defp dispatch(%__MODULE__{verb: :config_template, opts: opts}), do: config_template(opts)
  defp dispatch(%__MODULE__{verb: :reset_password, opts: opts}), do: reset_password(opts)
  defp dispatch(%__MODULE__{verb: :thumbnails, opts: opts}), do: thumbnails(opts)

  ## Verbos

  # Diagnóstico de leitura: linhas secas, uma por fato. Código 3 quando o
  # ambiente está quebrado (banco ou armazenamento inacessíveis); achados
  # operacionais (nenhum backup ainda, migração pendente) são informação,
  # não falha.
  defp doctor do
    IO.puts("versão: #{version_string()}")
    db_ok = doctor_db?()
    storage_ok = doctor_storage()
    doctor_backup()
    doctor_migrations()

    if db_ok and storage_ok do
      @exit_ok
    else
      @exit_environment
    end
  end

  defp doctor_backup do
    status = Backup.status()

    enabled =
      case status.state do
        :disabled -> "desabilitado"
        _other -> "habilitado"
      end

    retention = retention_summary(status.keep_last, status.max_age_days)

    IO.puts("backup: #{enabled} (agendamento: #{status.schedule}, retenção: #{retention})")
    IO.puts("último backup: #{last_backup_text(status)}")
    if status.next_at, do: IO.puts("próximo backup: #{DateTime.to_iso8601(status.next_at)}")
    warn_backup_filesystem()
  end

  defp doctor_db? do
    case repo_db_path() do
      {:ok, path} ->
        doctor_db?(path)

      {:error, :no_config} ->
        IO.puts("banco de dados: config ausente (`config :taina, Taina.Repo, :database`)")
        false
    end
  end

  defp doctor_db?(path) do
    case db_reachable?(path) do
      :ok ->
        IO.puts("banco de dados: #{path} (acessível)")
        true

      {:error, reason} ->
        IO.puts("banco de dados: #{path} (não acessível: #{inspect(reason)})")
        false
    end
  end

  defp doctor_migrations do
    case migrations_status() do
      {:ok, applied, pending} ->
        IO.puts("migrações: #{applied} aplicadas, #{pending} pendentes")

      {:error, reason} ->
        IO.puts("migrações: não foi possível ler (#{inspect(reason)})")
    end
  end

  defp doctor_storage do
    case Application.get_env(:taina, :storage_root) do
      root when is_binary(root) ->
        storage_healthy?(root)

      _other ->
        IO.puts("armazenamento: config ausente (`config :taina, :storage_root`)")
        false
    end
  end

  defp ensure_repo do
    with {:ok, _} <- Application.ensure_all_started(:ecto_sqlite3) do
      start_repo_if_needed()
    end
  end

  defp error(message), do: IO.puts(:stderr, message)

  defp last_backup_text(%{at: nil, state: :not_configured}), do: "sem destino configurado"
  defp last_backup_text(%{at: nil, state: :unreadable}), do: "destino ilegível agora"

  defp last_backup_text(%{at: nil, state: :disabled}) do
    case backup_dir(nil) do
      {:ok, _dir} -> "nenhum ainda"
      {:error, :no_dir} -> "sem destino configurado"
    end
  end

  defp last_backup_text(%{at: nil}), do: "nenhum ainda"

  defp last_backup_text(%{at: at, bytes: bytes} = status) do
    overdue = if status.overdue?, do: " (atrasado)", else: ""
    copies = "#{copy_count(status.count)} (#{format_bytes(status.total_bytes)})"
    "#{DateTime.to_iso8601(at)} (#{format_bytes(bytes)})" <> overdue <> ", " <> copies
  end

  defp backup_count(1), do: "1 backup antigo"
  defp backup_count(count), do: "#{count} backups antigos"

  defp copy_count(1), do: "1 cópia"
  defp copy_count(count), do: "#{count} cópias"

  defp day_count(1), do: "1 dia"
  defp day_count(count), do: "#{count} dias"

  defp kept_count(1), do: "1 mantido"
  defp kept_count(count), do: "#{count} mantidos"

  defp retention_summary(0, 0), do: "sem limite"
  defp retention_summary(keep_last, 0) when keep_last > 0, do: "manter #{copy_count(keep_last)}"
  defp retention_summary(0, max_age_days) when max_age_days > 0, do: "máximo #{day_count(max_age_days)}"

  defp retention_summary(keep_last, max_age_days) when keep_last > 0 and max_age_days > 0,
    do: "manter #{copy_count(keep_last)}, máximo #{day_count(max_age_days)}"

  defp warn_backup_filesystem do
    config = Application.get_env(:taina, :backup, [])

    with dir when is_binary(dir) <- Keyword.get(config, :dir),
         {:ok, db_path} <- repo_db_path(),
         true <- same_filesystem?(dir, Path.dirname(db_path)) do
      IO.puts("aviso backup: diretório de backup no mesmo disco do banco de dados")
    else
      _other -> :ok
    end
  end

  defp same_filesystem?(left, right) do
    with {:ok, left_stat} <- stat_device(left),
         {:ok, right_stat} <- stat_device(right) do
      left_stat.major_device == right_stat.major_device and
        left_stat.minor_device == right_stat.minor_device
    else
      _other -> false
    end
  end

  defp stat_device(path) do
    # The path comes from operator configuration (backup destination or Repo database).
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    File.stat(path)
  end

  # Só nomes `YYYYMMDDHHMMSS_descricao.exs` contam: outros arquivos no dir
  # (do editor ou de tooling) não são migração.
  defp migration_version(file) do
    case Regex.run(~r/^(\d+)_.+\.exs$/, file) do
      [_, version] -> String.to_integer(version)
      _other -> nil
    end
  end

  defp migration_versions do
    case File.ls(migrations_dir()) do
      {:ok, files} ->
        {:ok, for(file <- files, version = migration_version(file), do: version)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp migrations_dir, do: Path.join(:code.priv_dir(:taina), "repo/migrations")

  # Aplicadas lidas da tabela do Ecto no banco, pendentes por diferença com os
  # arquivos de migração do app. Leitura à margem do Repo, como o Backup.
  defp migrations_status do
    with {:ok, path} <- repo_db_path(),
         {:ok, conn} <- open_readonly(path) do
      try do
        count_migrations(conn)
      after
        Exqlite.Sqlite3.close(conn)
      end
    end
  end

  defp open_readonly(path) do
    with {:ok, _apps} <- Application.ensure_all_started(:exqlite) do
      Exqlite.Sqlite3.open(path, mode: [:readonly])
    end
  end

  defp terminal_input do
    case :io.get_password() do
      :eof -> stdin_input()
      input -> to_binary(input)
    end
  end

  defp to_binary(input), do: IO.iodata_to_binary(input)

  defp thumbnails(opts) do
    with :ok <- ensure_repo(), {:ok, results} <- Taina.ThumbnailOperator.regenerate(Keyword.get(opts, :tekoa)) do
      Enum.each(results, fn {tekoa, counts} ->
        IO.puts(
          "#{tekoa.name}: #{Map.get(counts, :rendered, 0)} geradas, " <>
            "#{Map.get(counts, :gone, 0)} ausentes, " <>
            "#{Map.get(counts, :failed, 0)} falharam"
        )
      end)

      @exit_ok
    else
      {:error, reason} ->
        error("miniaturas falharam: #{inspect(reason)}")
        @exit_domain_failure
    end
  end

  defp storage_healthy?(root) do
    if File.dir?(root) do
      print_storage_line(root)
      true
    else
      IO.puts("armazenamento: #{root} (diretório não existe)")
      false
    end
  end

  defp start_sqlite do
    case Application.ensure_all_started(:exqlite) do
      {:ok, _apps} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp start_repo_if_needed do
    case Process.whereis(Taina.Repo) do
      nil -> start_repo()
      _pid -> :ok
    end
  end

  # O `eval` carrega a aplicação sem startar: o app do NIF do SQLite pode não
  # estar no ar (o Repo não é started aqui). Start mínimo, sem supervision tree.
  defp start_repo do
    case Taina.Repo.start_link() do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp prompt_password(prompt) do
    IO.write(:stderr, prompt)
    prompt_input()
  rescue
    _ -> stdin_input()
  end

  defp prompt_input do
    if function_exported?(:io, :get_password, 0), do: terminal_input(), else: stdin_input()
  end

  defp print_storage_line(root) do
    case free_bytes(root) do
      {:ok, bytes} -> IO.puts("armazenamento: #{root} (#{format_bytes(bytes)} livres)")
      :error -> IO.puts("armazenamento: #{root} (espaço livre: desconhecido)")
    end
  end

  defp run_backup(dir) do
    case start_sqlite() do
      :ok ->
        case Backup.run(dir: dir) do
          {:ok, %{archive: archive}} ->
            IO.puts(archive)
            @exit_ok

          {:error, reason} ->
            error("backup falhou: #{inspect(reason)}")
            @exit_domain_failure
        end

      {:error, reason} ->
        error("backup indisponível: #{inspect(reason)}")
        @exit_environment
    end
  end

  defp run_backup_prune(dir) do
    case Backup.prune(dir: dir) do
      {:ok, %{deleted: 0, kept: kept}} ->
        IO.puts("nenhum backup antigo para remover (#{kept_count(kept)})")
        @exit_ok

      {:ok, %{deleted: deleted, kept: kept, freed_bytes: freed}} ->
        IO.puts("removidos #{backup_count(deleted)} (#{format_bytes(freed)} liberados, #{kept_count(kept)})")
        @exit_ok

      {:error, reason} ->
        error("limpeza de backups falhou: #{inspect(reason)}")
        @exit_domain_failure
    end
  end

  defp restore(opts) do
    case start_sqlite() do
      :ok ->
        case Backup.restore(Keyword.get(opts, :archive)) do
          {:ok, :restored} ->
            IO.puts("restaurado: banco e armazenamento no estado do backup")
            @exit_ok

          {:error, reason} ->
            error("restore falhou: #{inspect(reason)}")
            @exit_domain_failure
        end

      {:error, reason} ->
        error("restore indisponível: #{inspect(reason)}")
        @exit_environment
    end
  end

  defp reset_password_error(:not_found) do
    error("usuário não encontrado")
    @exit_domain_failure
  end

  defp reset_password_error(:invalid_password) do
    error("a senha precisa ter pelo menos 8 caracteres")
    @exit_domain_failure
  end

  defp reset_password_error(:not_bootstrapped) do
    error("a comunidade ainda não foi criada")
    @exit_domain_failure
  end

  defp reset_password_error(reason) do
    error("reset falhou: #{inspect(reason)}")
    @exit_environment
  end

  defp reset_password(opts) do
    with :ok <- ensure_repo(),
         {:ok, password} <- read_password(),
         {:ok, _ava} <- Taina.AccountOperator.reset_password(Keyword.get(opts, :username), password) do
      IO.puts("senha atualizada")
      @exit_ok
    else
      {:error, reason} ->
        reset_password_error(reason)
    end
  end

  defp stdin_input do
    case IO.gets("") do
      :eof -> ""
      {:error, _reason} -> ""
      input -> to_binary(input)
    end
  end

  defp usage do
    IO.puts(:stderr, @usage)
    @exit_usage
  end

  defp version_string, do: to_string(Application.spec(:taina, :vsn))

  ## Borda com o sistema

  defp version do
    IO.puts(version_string())
    @exit_ok
  end

  # Espaço livre de verdade (o que sobra no disco, não a cota do app): lê o
  # `df -k` do sistema. Sem df na caixa, o diagnóstico diz "desconhecido" em
  # vez de mentir.
  defp free_bytes(path) do
    case System.find_executable("df") do
      nil ->
        :error

      _df ->
        # System.cmd passes arguments directly without invoking a shell.
        case System.cmd("df", ["-k", path]) do
          {output, 0} -> parse_free_bytes(output)
          {_output, _status} -> :error
        end
    end
  end

  # A última linha do `df -k` é a linha de dados; o campo "Available" é o
  # quarto (em blocos de 1K). Montagem estranha degrada para :error.
  defp parse_free_bytes(output) do
    with [line | _rest] <- output |> String.split("\n", trim: true) |> Enum.reverse(),
         [_fs, _blocks, _used, avail | _more] <- String.split(line, " ", trim: true),
         {kb, _rest} <- Integer.parse(avail) do
      {:ok, kb * 1024}
    else
      _other -> :error
    end
  end

  # Espelho de TainaWeb.CoreComponents.format_bytes/1 (convenção pt-BR, vírgula
  # decimal): o CLI não pode depender da camada web, então a cópia mora aqui.
  defp format_bytes(bytes) when bytes < 1024, do: "#{bytes} B"

  defp format_bytes(bytes) do
    {value, unit} =
      cond do
        bytes >= 1024 ** 4 -> {bytes / 1024 ** 4, "TB"}
        bytes >= 1024 ** 3 -> {bytes / 1024 ** 3, "GB"}
        bytes >= 1024 ** 2 -> {bytes / 1024 ** 2, "MB"}
        true -> {bytes / 1024, "KB"}
      end

    text =
      if value >= 10 do
        value |> round() |> Integer.to_string()
      else
        value |> Float.round(1) |> :erlang.float_to_binary(decimals: 1) |> String.replace(".", ",")
      end

    "#{text} #{unit}"
  end

  defp repo_db_path do
    case Application.get_env(:taina, Taina.Repo) do
      config when is_list(config) ->
        case Keyword.get(config, :database) do
          path when is_binary(path) -> {:ok, path}
          _other -> {:error, :no_config}
        end

      _other ->
        {:error, :no_config}
    end
  end
end
