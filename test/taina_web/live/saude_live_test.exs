defmodule TainaWeb.SaudeLiveTest do
  @moduledoc """
  Tela "Saúde da comunidade" (docs/web-revamp-spec.md 6.4): linhas de status
  com ícone e palavra juntos, nunca só cor; detalhes recolhíveis; o rodapé
  que diz quem cuida e, para quem cuida, o passo "Fazer backup agora". Um
  teste por board do Penpot: `morador`, `zelador` e `atenção` (os três no
  componente puro do corpo, que decide cada linha do dado, mais os caminhos
  vivos na LiveView). Mutando config de backup, roda sem async.
  """

  # This module changes global application backup configuration.
  use TainaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Ecto.Changeset
  alias Taina.Maraca
  alias Taina.Nhaman.Backup
  alias Taina.Repo
  alias Taina.Scope

  @gb 1024 * 1024 * 1024

  setup do
    tekoa = tekoa_fixture()
    original = Application.fetch_env!(:taina, :backup)
    on_exit(fn -> Application.put_env(:taina, :backup, original) end)

    Application.put_env(:taina, :backup, enabled: false, dir: nil)

    %{
      tekoa: tekoa,
      zelador: zelador_fixture(tekoa, %{display_name: "Ana"}),
      morador: active_ava_fixture(tekoa, %{display_name: "Bruno"})
    }
  end

  # board `morador` (componente puro: topo enxuto e detalhes fechados)
  test "board morador: topo enxuto, atalho clicável e o rodapé nomeando quem cuida", %{conn: _conn} do
    html = saude_body_html(zelador?: false, zeladores: ["Ana"], backup: {:ok, %{at: now(), bytes: 100}})

    assert html =~ "ESTADO DA NUVEM"
    assert html =~ "status-line--ok"
    assert html =~ "Backup em dia"
    assert html =~ "Espaço de sobra"
    assert html =~ ~S(href="/armazenamento?return_to=%2Fsaude")

    # o rodapé do board: quem cuida, pelo nome, e o cuidado é da máquina
    assert html =~ "Quem cuida da nuvem é Ana. Cuida da máquina, não dos arquivos."

    # quem não cuida não ganha o botão do backup
    refute html =~ "Fazer backup agora"

    # atualização em dia e fila vazia não ocupam o topo
    refute html =~ "Tudo no ar"
    refute html =~ "Atualizações em dia"

    # detalhes fechados por padrão para moradores
    assert html =~ ~S(<details class="saude-details">)
    refute html =~ ~S(<details class="saude-details" open>)
  end

  test "morador com caixa saudável lê o nome de quem cuida, mesmo com a verificação desligada", %{
    conn: _conn
  } do
    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        backup: {:ok, %{at: now(), bytes: 100}},
        update_status: %{running: "0.2.0", result: :check_off}
      )

    assert html =~ "Quem cuida da nuvem é Ana. Cuida da máquina, não dos arquivos."
    refute html =~ "Vale falar com quem cuida"
    refute html =~ "status-line--unknown"
  end

  test "atualização disponível vira uma linha de atenção no topo", %{conn: _conn} do
    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        backup: {:ok, %{at: now(), bytes: 100}},
        update_status: %{running: "0.2.0", result: {:update_available, "0.3.0"}}
      )

    assert html =~ "Atualização disponível"
    assert html =~ ~S(status-line--attention)
    assert html =~ "Nova versão 0.3.0 disponível."
  end

  # board `zelador` (componente puro: o passo de quem cuida)
  test "board zelador: 'Fazer backup agora' e a parte de quem cuida no rodapé", %{conn: _conn} do
    Application.put_env(:taina, :backup, enabled: true, dir: backup_dir())

    html = saude_body_html(zelador?: true, zeladores: ["Ana"], backup: {:ok, %{at: now(), bytes: 100}})

    assert html =~ "Fazer backup agora"
    assert html =~ "Você cuida da nuvem. O backup é a sua parte; os arquivos continuam de cada um."
    assert html =~ ~S(<details class="saude-details" open>)
  end

  # board `atenção` (componente puro: atenção e problema na mesma tela)
  test "board atenção: disco em atenção, backup falhado em problema e a saída é falar com quem cuida", %{
    conn: _conn
  } do
    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        stats: %{used_bytes: @gb, quota_bytes: @gb},
        backup: {:error, :unreadable}
      )

    assert html =~ ~S(status-line--attention)
    assert html =~ "Disco quase cheio"

    assert html =~ ~S(status-line--problem)
    assert html =~ "Último backup falhou"

    assert html =~ "Vale falar com quem cuida da nuvem. Ninguém perdeu arquivo."
  end

  test "disco físico quase cheio marca a linha existente de espaço em atenção", %{conn: _conn} do
    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        stats: %{
          used_bytes: 0,
          quota_bytes: nil,
          disk_total_bytes: 100,
          disk_free_bytes: 10
        },
        backup: {:ok, %{at: now(), bytes: 100}}
      )

    assert html =~ ~S(status-line--attention)
    assert html =~ "Disco quase cheio"
    assert Enum.count_until(Regex.scan(~r/status-line__title/, html), 3) == 2
  end

  # load error (componente puro: o contexto não falha sob demanda)
  test "degradado: cartão de erro quando a nuvem não responde", %{conn: _conn} do
    html = render_component(&TainaWeb.SaudeLive.saude_body/1, %{load_error: true, painel: nil})

    assert html =~ "error-card"
    assert html =~ "Não conseguimos falar com a nuvem agora."
    assert html =~ "Tentar de novo"
    refute html =~ "ESTADO DA NUVEM"
  end

  test "morador lê as linhas do presente: backup ainda não houve, verificação nos detalhes", %{
    conn: conn,
    morador: morador
  } do
    Application.put_env(:taina, :backup, enabled: true, dir: backup_dir())

    {:ok, lv, html} = conn |> log_in(morador) |> live(~p"/saude")

    assert html =~ "ESTADO DA NUVEM"

    # caixa nova: nunca houve backup, e isso é atenção (âmbar), não problema
    assert html =~ "status-line--attention"
    assert html =~ "Nenhum backup ainda"

    # o default soberano: a verificação desligada mora nos detalhes
    assert html =~ "Verificação automática desligada."
    refute html =~ "status-line--unknown"

    # com algo em atenção, a saída do morador é falar com quem cuida
    assert html =~ "Vale falar com quem cuida da nuvem. Ninguém perdeu arquivo."

    # sem botão para quem não cuida
    refute has_element?(lv, ~S(button[phx-click="run_backup"]))
  end

  test "zelador com backup configurado ganha o passo 'Fazer backup agora'", %{
    conn: conn,
    tekoa: tekoa,
    zelador: zelador
  } do
    Application.put_env(:taina, :backup, enabled: true, dir: backup_dir())

    {:ok, lv, html} = conn |> log_in(zelador) |> live(~p"/saude")

    assert html =~ "Nenhum backup ainda"
    assert has_element?(lv, ~S(button[phx-click="run_backup"]))

    lv |> element(~S(button[phx-click="run_backup"])) |> render_click()

    assert render(lv) =~ "Backup a caminho. Volte daqui a pouco para conferir."
    assert {:ok, %{events: events}} = Maraca.list_events(Scope.new(zelador, tekoa))
    event = Enum.find(events, &(&1.tipo == "backup_scheduled"))
    assert %{tipo: "backup_scheduled"} = event
    assert event.tipo == "backup_scheduled"
    assert event.payload["actor"] == zelador.public_id
  end

  test "disabled backup does not become up to date when an archive exists", %{
    conn: conn,
    morador: morador
  } do
    dir = backup_dir()
    archive = Path.join(dir, Backup.archive_filename(now()))
    File.write!(archive, "existing archive")
    Application.put_env(:taina, :backup, enabled: false, dir: dir)

    {:ok, _lv, html} = conn |> log_in(morador) |> live(~p"/saude")

    assert html =~ "Backup desativado"
    refute html =~ "Backup em dia"
    assert html =~ "status-line--attention"
  end

  test "zelador com backup desativado ve o estado, sem botao", %{conn: conn, zelador: zelador} do
    {:ok, lv, html} = conn |> log_in(zelador) |> live(~p"/saude")

    assert html =~ "Backup desativado"
    assert html =~ "Você cuida da nuvem. O backup é a sua parte; os arquivos continuam de cada um."
    refute has_element?(lv, ~S(button[phx-click="run_backup"]))
  end

  test "disco acabando é atenção: ícone e palavra junto, nunca alarme", %{
    conn: conn,
    tekoa: tekoa,
    morador: morador
  } do
    Repo.with_tekoa(tekoa.public_id, fn ->
      {:ok, tekoa |> Changeset.change(storage_used_bytes: tekoa.storage_quota_bytes) |> Repo.update!()}
    end)

    {:ok, _lv, html} = conn |> log_in(morador) |> live(~p"/saude")

    assert html =~ "status-line--attention"
    assert html =~ "Disco quase cheio"
    assert html =~ "Vale falar com quem cuida da nuvem. Ninguém perdeu arquivo."
  end

  test "Saúde renderiza a casca page com o título no cabeçalho (a casca é quem possui o título)", %{
    conn: conn,
    morador: morador
  } do
    {:ok, lv, _html} = conn |> log_in(morador) |> live(~p"/saude")

    assert has_element?(lv, ".page-header__title", "Saúde da comunidade")
  end

  test "unrelated messages leave the live view unchanged", %{conn: conn, morador: morador} do
    {:ok, lv, _html} = conn |> log_in(morador) |> live(~p"/saude")
    html = render(lv)

    send(lv.pid, {:unrelated_pubsub_event, :ignored})

    assert render(lv) == html
  end

  test "backup atrasado aparece em atenção com o agendamento que não rodou", %{conn: _conn} do
    backup = %{
      state: :ok,
      at: now(),
      bytes: 512,
      count: 1,
      total_bytes: 512,
      overdue?: true,
      schedule: "0 4 * * *",
      next_at: nil,
      keep_last: 7,
      max_age_days: 0
    }

    html = saude_body_html(zelador?: false, zeladores: ["Ana"], backup: backup)

    assert html =~ "Backup atrasado"
    assert html =~ "status-line--attention"
    assert html =~ "O agendamento esperado não rodou."
  end

  test "falha recente no mural vira problema e a cópia anterior continua salva", %{conn: _conn} do
    archive_at = now()
    failed_at = DateTime.shift(archive_at, minute: 1)

    backup = %{
      state: :ok,
      at: archive_at,
      bytes: 512,
      count: 1,
      total_bytes: 512,
      overdue?: false,
      schedule: "0 4 * * *",
      next_at: nil,
      keep_last: 7,
      max_age_days: 0
    }

    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        backup: backup,
        latest_backup_event: %{tipo: "backup_failed", inserted_at: failed_at}
      )

    assert html =~ "Último backup falhou"
    assert html =~ "status-line--problem"
    assert html =~ "A tentativa recente falhou."
    assert html =~ "continua salva"
  end

  test "tarefas em andamento aparecem no detalhe e no botão do zelador", %{conn: _conn} do
    Application.put_env(:taina, :backup, enabled: true, dir: backup_dir())

    html =
      saude_body_html(
        zelador?: true,
        zeladores: ["Ana"],
        backup: %{state: :ok, at: now(), bytes: 100, overdue?: false},
        jobs: %{backups: 1, renditions: 2}
      )

    assert html =~ "Tarefas em andamento"
    assert html =~ "Em andamento:"
    assert html =~ "backup em andamento"
    assert html =~ "preparando 2 miniaturas"
    assert html =~ "Backup em andamento"
    assert html =~ ~S(aria-busy="true")
    assert html =~ "disabled"
  end

  test "clicar em fazer backup já mostra andamento quando a fila segura o trabalho", %{
    conn: conn,
    zelador: zelador
  } do
    Application.put_env(:taina, :backup, enabled: true, dir: backup_dir())

    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/saude")
    assert has_element?(lv, ~S(button[phx-click="run_backup"]), "Fazer backup agora")

    Oban.Testing.with_testing_mode(:manual, fn ->
      :sys.replace_state(lv.pid, fn state ->
        Process.put(:oban_testing, :manual)
        state
      end)

      lv |> element(~S(button[phx-click="run_backup"])) |> render_click()

      assert has_element?(lv, ~S(button[aria-busy="true"]), "Backup em andamento")
      assert has_element?(lv, ~S(button[disabled]))
    end)
  end

  test "detalhes recolhíveis da rotina, da versão e do atalho de espaço", %{conn: _conn} do
    backup = %{
      state: :ok,
      at: now(),
      bytes: 2_048,
      count: 2,
      total_bytes: 4_096,
      overdue?: false,
      schedule: "0 4 * * *",
      next_at: nil,
      keep_last: 3,
      max_age_days: 0
    }

    html =
      saude_body_html(
        zelador?: false,
        zeladores: ["Ana"],
        backup: backup,
        stats: %{used_bytes: 100 * 1024 * 1024, quota_bytes: @gb}
      )

    assert html =~ "Detalhes da caixa e do backup"
    assert html =~ "Frequência"
    assert html =~ "Todo dia às 01:00"
    assert html =~ "Cópias guardadas"
    assert html =~ "2 cópias"
    assert html =~ "Mantém as últimas 3 cópias"
    assert html =~ "Onde fica"
    assert html =~ "Cópia local nesta caixa, sem criptografia."
    assert html =~ "Versão do Tainá"
    assert html =~ "Versão 0.2.0 instalada, em dia."
    assert html =~ ~S(href="/armazenamento?return_to=%2Fsaude")
    refute html =~ ~S(href="/moradores")
    refute html =~ ~S(href="/mural")
    refute html =~ "DA CAIXA E DA COMUNIDADE"
    refute html =~ "ROTINA DE BACKUP"
  end

  defp saude_body_html(opts) do
    painel =
      %{
        stats: Keyword.get(opts, :stats, %{used_bytes: 0, quota_bytes: @gb}),
        backup: Keyword.fetch!(opts, :backup),
        update_status: Keyword.get(opts, :update_status, %{running: "0.2.0", result: :up_to_date}),
        zelador?: Keyword.fetch!(opts, :zelador?),
        zeladores: Keyword.fetch!(opts, :zeladores),
        jobs: Keyword.get(opts, :jobs, %{}),
        latest_backup_event: Keyword.get(opts, :latest_backup_event)
      }

    render_component(&TainaWeb.SaudeLive.saude_body/1, %{load_error: false, painel: painel})
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp backup_dir do
    dir = Path.join(System.tmp_dir!(), "taina_saude_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end
end
