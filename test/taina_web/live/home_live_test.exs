defmodule TainaWeb.HomeLiveTest do
  @moduledoc """
  O hub (`/`, docs/web-revamp-spec.md 6.1): cabeçalho, CareLine com pedido,
  Serviços, Da comunidade com meta viva, Espaço da comunidade e Recentes.
  Cobre os quatro estados dos boards: padrão, com pedido, recentes vazio e
  degradado (este último no componente puro do corpo, já que as chamadas de
  contexto não falham de propósito no teste).
  """

  # Mudar a configuração global de backup exige testes sem async.
  use TainaWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Taina.Maraca
  alias Taina.Nhaman.Backup
  alias Taina.Scope
  alias Taina.Ybira
  alias TainaWeb.HomeLive

  test "sem sessão, redireciona para o login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/")
  end

  test "padrão: cabeçalho, serviços, comunidade, espaço e recentes", %{conn: conn} do
    tekoa = tekoa_fixture(%{name: "Quilombo do Café"})
    ana = zelador_fixture(tekoa, %{display_name: "Ana"})
    active_ava_fixture(tekoa, %{display_name: "Bruno"})
    {:ok, _invite} = Maraca.invite_user(ana, tekoa)
    {:ok, file} = Ybira.upload(Scope.new(ana, tekoa), tmp_upload_fixture("oi", "ata.txt"))

    {:ok, lv, html} = conn |> log_in(ana) |> live(~p"/")

    # HubHeader: saudação com o nome da pessoa, comunidade em destaque e avatar.
    assert has_element?(lv, ".hub-header")
    assert lv |> element(".hub-header__greeting") |> render() =~ ", Ana"
    assert has_element?(lv, ".hub-header__community", "Quilombo do Café")
    assert has_element?(lv, ~S(.hub-header a[aria-label="Sua conta"]))

    # Serviços: dois cartões, os mesmos do board.
    assert has_element?(lv, ".service-card", "Documentos")
    assert has_element?(lv, ".service-card", "Galeria")
    assert html =~ "Arquivos da casa e da praça"
    assert html =~ "Fotos da casa e da praça"

    # Sem pedido, a linha de cuidado não existe.
    refute has_element?(lv, ".care-line")

    # Da comunidade: as três linhas cívicas com meta viva.
    assert has_element?(lv, ".list-row--civic", "Mural")
    assert html =~ "Nada aconteceu ainda"
    assert has_element?(lv, ".list-row--civic", "Saúde da comunidade")
    assert has_element?(lv, ".list-row--civic", "Moradores")
    assert html =~ "2 pessoas na comunidade"

    # Espaço da comunidade no cartão compacto, com o destino dos detalhes.
    assert has_element?(lv, ".storage-card", "Espaço da comunidade")
    assert has_element?(lv, ~S(.storage-card a[href="/armazenamento"]))
    assert has_element?(lv, ".storage-card__meta", "de 1,0 GB usados")

    # Recentes: metadados separados por vírgula, sem a zona no meio.
    assert has_element?(lv, ".list-row--file", "ata.txt")
    assert html =~ "Texto, 2 B, hoje"
    assert has_element?(lv, ~s(a[href="/documentos/#{file.rkey}"]))
  end

  test "ordem do hub: Serviços, Recentes, Da comunidade e Espaço da comunidade", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, _lv, html} = conn |> log_in(ana) |> live(~p"/")

    assert {services, _} = :binary.match(html, ~S(>Serviços</h2>))
    assert {recent, _} = :binary.match(html, ~S(>Recentes</h2>))
    assert {community, _} = :binary.match(html, ~S(>Da comunidade</h2>))
    assert {storage, _} = :binary.match(html, "Espaço da comunidade")

    assert services < recent
    assert recent < community
    assert community < storage
  end

  test "recentes: foto abre na galeria e documento abre em documentos", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})
    scope = Scope.new(ana, tekoa)

    {:ok, photo} = Ybira.upload(scope, tmp_image_fixture(filename: "foto.jpg"))
    {:ok, document} = Ybira.upload(scope, tmp_upload_fixture("oi", "ata.txt"))

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    assert photo.mime == "image/jpeg"
    assert has_element?(lv, ~s(a[href="/galeria/#{photo.rkey}"]))
    assert has_element?(lv, ~s(a[href="/documentos/#{document.rkey}"]))
  end

  test "com pedido: CareLine no topo do hub, apontando para os pedidos", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})
    carla = active_ava_fixture(tekoa, %{display_name: "Carla"})
    {:ok, file} = Ybira.upload(Scope.new(ana, tekoa), tmp_upload_fixture("oi", "carta.txt"))
    {:ok, _pedido} = Maraca.pedir_acesso(Scope.new(carla, tekoa), "ypy.file.v0", file.rkey, "Preciso ler")

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    assert has_element?(lv, ".care-line", "Carla pediu para abrir um arquivo da sua casa")
    assert has_element?(lv, ".care-line", "Responder")
    assert has_element?(lv, ~S(.care-line[href="/conta/pedidos"]))
  end

  test "recentes vazio: estado honesto, sem chamada para agir", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, html} = conn |> log_in(ana) |> live(~p"/")

    assert has_element?(lv, ".empty-state", "Nada recente")
    assert html =~ "O que chegar de novo aparece aqui."
    refute html =~ "Enviar arquivos"
    refute has_element?(lv, ".list-row--file")

    # O resto do hub continua vivo acima.
    assert has_element?(lv, ".service-card", "Documentos")
    assert has_element?(lv, ".storage-card")
  end

  test "recentes para em quatro itens", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})
    scope = Scope.new(ana, tekoa)

    for n <- 1..5 do
      {:ok, _file} = Ybira.upload(scope, tmp_upload_fixture("oi", "arquivo-#{n}.txt"))
    end

    {:ok, _lv, html} = conn |> log_in(ana) |> live(~p"/")

    assert Enum.count_until(Regex.scan(~r/list-row--file/, html), 5) == 4
  end

  test "envio rapido: FAB mobile e botao discreto no desktop", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    assert has_element?(
             lv,
             ~S(#hub-upload-fab.fab.fab--subtle[href="/documentos/enviar?return_to=%2F"]),
             "Enviar"
           )

    assert has_element?(
             lv,
             ~S(#hub-upload-button.hide-mobile[href="/documentos/enviar?return_to=%2F"]),
             "Enviar"
           )
  end

  test "instalação: diálogo escondido por padrão e âncora do hook no hub", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    assert has_element?(
             lv,
             ~S(#pwa-install-anchor[phx-hook="PwaInstallPrompt"][hidden])
           )

    refute has_element?(lv, "#pwa-install-dialog")
  end

  test "instalação: modo nativo oferece instalar agora ou depois", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    html = render_hook(lv, "pwa_prompt_ready", %{"mode" => "native"})

    assert html =~ "Instale o Tainá na tela inicial"
    assert has_element?(lv, "#pwa-install-dialog")
    assert has_element?(lv, "#pwa-install-dialog", "Instalar agora")
    assert has_element?(lv, "#pwa-install-dialog", "Agora não")
    refute html =~ "Compartilhar"

    lv |> element("#pwa-install-dialog button", "Instalar agora") |> render_click()
    assert_push_event(lv, "pwa_trigger_install", %{})

    lv |> element("#pwa-install-dialog button", "Agora não") |> render_click()
    refute has_element?(lv, "#pwa-install-dialog")
    assert_push_event(lv, "pwa_prompt_dismissed", %{})
  end

  test "instalação: modo iOS mostra os passos do Safari", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    html = render_hook(lv, "pwa_prompt_ready", %{"mode" => "ios"})

    assert html =~ "Compartilhar"
    assert html =~ "Adicionar à Tela de Início"
    assert has_element?(lv, "#pwa-install-dialog", "Entendi")
    refute html =~ "Instalar agora"

    lv |> element("#pwa-install-dialog button", "Entendi") |> render_click()
    refute has_element?(lv, "#pwa-install-dialog")
    assert_push_event(lv, "pwa_prompt_dismissed", %{})
  end

  test "instalação: modo navegador mostra o caminho pelo menu", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    html = render_hook(lv, "pwa_prompt_ready", %{"mode" => "browser"})

    assert html =~ "Instalar aplicativo"
    assert html =~ "Adicionar à tela inicial"
    assert has_element?(lv, "#pwa-install-dialog", "Entendi")
    refute html =~ "Compartilhar"
  end

  test "instalação: modo inválido mantém o diálogo escondido", %{conn: conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    render_hook(lv, "pwa_prompt_ready", %{"mode" => "invalid"})

    refute has_element?(lv, "#pwa-install-dialog")
  end

  test "degradado: cartão de erro no topo e seções viram esqueleto", %{conn: _conn} do
    tekoa = tekoa_fixture(%{name: "Quilombo do Café"})
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})

    hub = %{
      care: {:ok, nil},
      community: {:error, :timeout},
      storage: {:error, :timeout},
      recent: {:error, :timeout}
    }

    html = render_component(&HomeLive.hub_body/1, %{hub: hub, scope: Scope.new(ana, tekoa)})

    assert html =~ "Não conseguimos falar com a nuvem agora."
    assert html =~ "Tentar de novo"
    assert html =~ "Falar com quem cuida"

    # As seções que dependem da nuvem esqueletam, não somem.
    assert html =~ "list-row"
    assert html =~ "skeleton"
    refute html =~ "Nada recente"

    # O que não depende da nuvem continua no ar: o morador ainda sabe ir para
    # Documentos e Galeria.
    assert html =~ "Documentos"
    assert html =~ "Galeria"
  end

  test "degradado parcial: só a seção que falhou esqueleta", %{conn: _conn} do
    tekoa = tekoa_fixture()
    ana = active_ava_fixture(tekoa, %{display_name: "Ana"})
    {:ok, file} = Ybira.upload(Scope.new(ana, tekoa), tmp_upload_fixture("oi", "ata.txt"))

    hub = %{
      care: {:ok, "Carla pediu para abrir um arquivo da sua casa"},
      community: {:ok, [community_row("Mural")]},
      storage: {:ok, %{used_bytes: 1024, quota_bytes: 1024 * 1024}},
      recent: {:error, :timeout}
    }

    html = render_component(&HomeLive.hub_body/1, %{hub: hub, scope: Scope.new(ana, tekoa)})

    assert html =~ "Não conseguimos falar com a nuvem agora."
    assert html =~ "Carla pediu para abrir um arquivo da sua casa"
    assert html =~ "Mural"
    assert html =~ "1,0 KB de 1,0 MB usados"
    refute html =~ "Nada recente"
    refute html =~ file.nome
  end

  test "hub mostra a falha recente do backup na Saúde da comunidade", %{conn: conn} do
    original = Application.fetch_env!(:taina, :backup)
    on_exit(fn -> Application.put_env(:taina, :backup, original) end)

    dir = Path.join(System.tmp_dir!(), "taina_home_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    archive_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.shift(minute: -1)
    File.write!(Path.join(dir, Backup.archive_filename(archive_at)), "archive")

    Application.put_env(:taina, :backup,
      enabled: true,
      dir: dir,
      schedule: "0 4 * * *",
      keep_last: 7,
      max_age_days: 0
    )

    tekoa = tekoa_fixture()
    ana = zelador_fixture(tekoa, %{display_name: "Ana"})
    :ok = Maraca.record_system_event(:backup_failed, %{})

    {:ok, lv, _html} = conn |> log_in(ana) |> live(~p"/")

    assert lv
           |> element(".list-row--civic", "Saúde da comunidade")
           |> render() =~ "Último backup falhou"
  end

  defp community_row(title) do
    %{mark: "mural", title: title, meta: "hoje", path: "/mural"}
  end
end
