defmodule TainaWeb.GalleryLiveTest do
  @moduledoc """
  A Galeria (docs/web-revamp-spec.md 6.3): um teste por estado dos boards
  (grade padrão, grade vazio, grade carregando, linha padrão, visualizador
  padrão e visualizador erro), mais os comportamentos que a tela preserva:
  paginação por cursor, filtro de zona na URL e os fluxos do visualizador
  (navegação, detalhes, publicar, excluir).
  """

  use TainaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Taina.Jaci.Photo
  alias Taina.Repo
  alias Taina.Scope
  alias Taina.Ybira
  alias Taina.Ybira.Media
  alias TainaWeb.GalleryLive

  setup do
    tekoa = tekoa_fixture()
    ava = active_ava_fixture(tekoa)
    scope = Scope.new(ava, tekoa)

    {:ok, first} = Ybira.upload(scope, tmp_image_fixture(filename: "primeira.jpg"))
    {:ok, second} = Ybira.upload(scope, tmp_image_fixture(filename: "segunda.jpg"))

    %{scope: scope, ava: ava, first: first, second: second}
  end

  # Board "Grade / padrao": fotos com thumbnail, FAB Enviar e abas como rotas.
  test "grade padrão: fotos com thumbnail, FAB Enviar e abas como rotas", %{
    conn: conn,
    ava: ava,
    first: first,
    second: second
  } do
    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria")

    assert has_element?(lv, ".photo-grid")
    assert html =~ "/files/#{first.rkey}/thumbnail/sm"
    assert html =~ "/files/#{second.rkey}/thumbnail/sm"

    # o conjunto inteiro cabe na primeira página: a linha do total do board aparece
    assert html =~ "2 fotos"

    # FAB "Enviar" leva ao envio (toda foto nasce na casa); o mesmo "Enviar"
    # mora no cabeçalho do desktop (a troca é do CSS, os dois ficam no DOM)
    assert has_element?(lv, ~S(.fab[href="/documentos/enviar?return_to=%2Fgaleria"]), "Enviar")
    assert has_element?(lv, ~S(.service-header a[href="/documentos/enviar?return_to=%2Fgaleria"]))

    # abas são rotas na barra de serviço, não segmented
    assert has_element?(lv, ~S(.service-tab-bar__item[href="/galeria"]), "Grade")
    assert has_element?(lv, ~S(.service-tab-bar__item[href="/galeria/linha-do-tempo"]), "Linha do tempo")
    assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Grade")
    refute has_element?(lv, ".segmented")

    # o board não desenha badge de zona no tile
    refute has_element?(lv, ".photo-grid__tag")
  end

  # Board "Grade / vazio": estado vazio honesto com a saída para enviar.
  test "grade vazio: estado honesto com a saída para enviar", %{
    conn: conn,
    ava: ava,
    scope: scope,
    first: first,
    second: second
  } do
    {:ok, _} = Ybira.delete_file(scope, first.rkey)
    {:ok, _} = Ybira.delete_file(scope, second.rkey)

    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria")

    assert has_element?(lv, ".empty-state", "Ainda não há fotos")
    assert html =~ "Quando alguém enviar uma foto, ela aparece aqui para toda a comunidade."
    assert has_element?(lv, ~S(.empty-state a[href="/documentos/enviar?return_to=%2Fgaleria"]), "Enviar uma foto")
    refute has_element?(lv, ".photo-grid__item")
    refute has_element?(lv, ".skeleton")
  end

  # Board "Grade / carregando": esqueleto no formato do alvo, sem spinner. A
  # carga em si é síncrona no handle_params, então o estado se exercita no
  # componente puro (a mesma peça que a tela renderiza), como no hub.
  test "grade carregando: esqueleto no formato do alvo, sem spinner", %{scope: scope} do
    html =
      render_component(&GalleryLive.gallery_content/1, %{
        g: %{
          current_scope: scope,
          live_action: :grid,
          zona: :tudo,
          next_cursor: nil,
          counts: nil,
          photo_ids: [],
          loaded: false,
          grid_error: false,
          timeline_cursor: nil,
          timeline_empty: true,
          timeline_error: false,
          current: nil,
          viewer_error: false,
          viewer_rkey: nil,
          show_confirm: false,
          show_details: false,
          show_zona: false,
          streams: %{photos: [], timeline_groups: []}
        }
      })

    assert html =~ "skeleton--photo-grid"
    assert html =~ "skeleton__tile"
    refute html =~ "spinner"
  end

  # Board "Linha / padrao": grupos por dia com o dia escrito ("4 de outubro"),
  # segunda aba selecionada, o mesmo FAB; sem contagem por grupo no board.
  test "linha padrão: grupos por dia com o dia escrito, segunda aba selecionada", %{
    conn: conn,
    ava: ava
  } do
    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria/linha-do-tempo")

    assert has_element?(lv, ".photo-grid")
    assert html =~ dia_escrito(Date.utc_today())
    assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Linha do tempo")
    refute html =~ "2 fotos"
    assert has_element?(lv, ~S(.fab[href="/documentos/enviar?return_to=%2Fgaleria%2Flinha-do-tempo"]), "Enviar")
  end

  # Board "Visualizador / padrao": fullscreen, media com FullSwap, navegação
  # pelo ViewerNav, legenda com o nome e o contador.
  test "visualizador navega entre fotos", %{conn: conn, ava: ava, first: first, second: second} do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria")

    # abre a mais recente (segunda) a partir da grade
    html = lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
    assert html =~ "1 de 2"
    assert html =~ "segunda.jpg"
    assert has_element?(lv, ~S(.viewer[phx-hook="ViewerNav"]))
    assert has_element?(lv, "#viewer-full-swap")

    # próxima = mais antiga
    lv |> element("button.viewer__nav--next") |> render_click()
    assert_patch(lv, ~p"/galeria/#{first.rkey}")
    assert render(lv) =~ "primeira.jpg"

    # fechar volta para a grade
    lv |> element("button[phx-click=close]") |> render_click()
    assert_patch(lv, ~p"/galeria")
  end

  test "visualizador anima a direcao da navegacao e nao guarda direcao ao reabrir", %{
    conn: conn,
    ava: ava,
    first: first,
    second: second
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria")

    # abre a mais recente (segunda) pela grade: sem direcao de entrada
    lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
    assert_patch(lv, ~p"/galeria/#{second.rkey}")
    refute has_element?(lv, ".viewer__slide--next")
    refute has_element?(lv, ".viewer__slide--prev")

    # proxima = mais antiga (posicao 2 da sequencia): entra pela direita
    lv |> element("button.viewer__nav--next") |> render_click()
    assert_patch(lv, ~p"/galeria/#{first.rkey}")
    assert has_element?(lv, ".viewer__slide--next")

    # anterior = volta para a posicao 1: entra pela esquerda
    lv |> element("button.viewer__nav--prev") |> render_click()
    assert_patch(lv, ~p"/galeria/#{second.rkey}")
    assert has_element?(lv, ".viewer__slide--prev")

    # fechar e reabrir pela grade nao carrega a direcao antiga
    lv |> element("button[phx-click=close]") |> render_click()
    assert_patch(lv, ~p"/galeria")

    lv |> element(~s(a[href="/galeria/#{first.rkey}"])) |> render_click()
    assert_patch(lv, ~p"/galeria/#{first.rkey}")
    refute has_element?(lv, ".viewer__slide--next")
    refute has_element?(lv, ".viewer__slide--prev")
  end

  test "fechar uma foto aberta pela linha do tempo volta para essa aba", %{
    conn: conn,
    ava: ava,
    second: second
  } do
    {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria/linha-do-tempo")

    lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
    assert_patch(lv, ~p"/galeria/#{second.rkey}")
    assert has_element?(lv, "#timeline-groups")
    refute has_element?(lv, "#photo-grid")

    lv |> element("button[phx-click=close]") |> render_click()
    assert_patch(lv, ~p"/galeria/linha-do-tempo")
  end

  # Board "Visualizador / erro": o casco fica de pé com o cartão calmo
  # ("Tentar de novo" e "Falar com quem cuida") e a frase honesta; sem trilha
  # carregada (link direto), o contador cala em vez de inventar "1 de 1".
  test "visualizador erro: casco com cartão calmo e frase honesta", %{conn: conn, ava: ava} do
    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria/rkey-que-nao-existe")

    assert has_element?(lv, ".viewer")
    assert html =~ "Não conseguimos abrir esta foto"
    assert html =~ "Não conseguimos falar com a nuvem agora."
    assert has_element?(lv, ".error-card", "Tentar de novo")
    assert has_element?(lv, ".error-card", "Falar com quem cuida")
    refute html =~ "1 de 1"

    # "Tentar de novo" mantém o estado honesto enquanto a foto não abre
    lv |> element(".error-card button", "Tentar de novo") |> render_click()
    assert render(lv) =~ "Não conseguimos abrir esta foto"

    # fechar volta para a grade
    lv |> element("#viewer-close") |> render_click()
    assert_patch(lv, ~p"/galeria")
  end

  test "foto na casa de outro morador leva para a tela de pedir acesso", %{conn: conn, ava: ava, scope: scope} do
    outra = active_ava_fixture(scope.tekoa, %{username: "outra"})
    {:ok, file} = Ybira.upload(Scope.new(outra, scope.tekoa), tmp_image_fixture(filename: "particular.jpg"))

    assert {:error, {_kind, %{to: to}}} = conn |> log_in(ava) |> live(~p"/galeria/#{file.rkey}")
    assert to == "/documentos/#{file.rkey}"
  end

  # A linha do total do board nomeia fotos e vídeos, separados por vírgula.
  test "a linha do total nomeia fotos e vídeos", %{conn: conn, ava: ava, scope: scope} do
    {:ok, _video} = Ybira.upload(scope, tmp_video_fixture("festa.mp4"))

    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria")

    assert html =~ "2 fotos, 1 vídeo"
    # vídeo sem thumbnail: o tile mostra o marcador de play
    assert has_element?(lv, ".photo-grid__video")
  end

  test "video com quadro extraido usa a thumbnail e mostra a duracao", %{
    conn: conn,
    ava: ava,
    scope: scope
  } do
    {:ok, video} = Ybira.upload(scope, tmp_video_fixture("album.mp4"))
    {:ok, video} = Ybira.get_file(scope, video.rkey)

    source = tmp_image_fixture(width: 64, height: 36, filename: "video-frame.jpg")
    unique = System.unique_integer([:positive])
    sm = Path.join(System.tmp_dir!(), "gallery_video_sm_#{unique}.webp")
    md = Path.join(System.tmp_dir!(), "gallery_video_md_#{unique}.webp")
    assert :ok = Media.thumbnail(source, sm, 400)
    assert :ok = Media.thumbnail(source, md, 1600)

    metadata = %{
      "width" => 64,
      "height" => 36,
      "duration_seconds" => 83.4,
      "thumbnails" => %{"sm" => sm, "md" => md}
    }

    assert {:ok, %Photo{}} =
             Repo.with_tekoa(scope.tekoa.public_id, fn ->
               %Photo{file_id: video.id}
               |> Photo.changeset(%{metadata: metadata})
               |> Repo.insert(
                 on_conflict: [set: [metadata: metadata, updated_at: DateTime.truncate(DateTime.utc_now(), :second)]],
                 conflict_target: :file_id
               )
             end)

    {:ok, grid, grid_html} = conn |> log_in(ava) |> live(~p"/galeria")
    assert grid_html =~ ~s(src="/files/#{video.rkey}/thumbnail/sm")
    assert has_element?(grid, ".photo-grid__video-badge", "1:23")
    refute has_element?(grid, ".photo-grid__video")

    {:ok, timeline, timeline_html} = conn |> log_in(ava) |> live(~p"/galeria/linha-do-tempo")
    assert timeline_html =~ ~s(src="/files/#{video.rkey}/thumbnail/sm")
    assert has_element?(timeline, ".photo-grid__video-badge", "1:23")
  end

  test "com páginas pela frente, a linha do total diz o conjunto inteiro", %{
    conn: conn,
    ava: ava,
    scope: scope
  } do
    # o limite da grade é 50: uma página cheia deixa cursor
    for n <- 1..50 do
      {:ok, _} = Ybira.upload(scope, tmp_image_fixture(filename: "extra-#{n}.jpg"))
    end

    {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria")

    assert has_element?(lv, "#grid-load-more")
    # o total é agregado no banco (Jaci.count_media/2): não depende da página
    assert html =~ "52 fotos"
  end

  # --- zonas casa/praca (RFC_003 D1/D2) ---

  describe "zonas casa/praca" do
    test "o padrão é o conjunto inteiro com a barra de origem e o selo da praça", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first,
      second: second
    } do
      {:ok, _} = Ybira.publicar_file(scope, first.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/galeria")

      assert html =~ "primeira.jpg"
      assert html =~ "segunda.jpg"

      assert has_element?(lv, ~S(.gallery-zones[aria-label="Filtrar por origem"]))
      assert has_element?(lv, ~S(.gallery-zones__pill--active[aria-current="page"]), "Todas")
      assert has_element?(lv, ~S(.gallery-zones__pill[href="/galeria?zona=casa"]), "Na casa")
      assert has_element?(lv, ~S(.gallery-zones__pill[href="/galeria?zona=praca"]), "Na praça")

      # o selo da praça aparece só na foto publicada, nunca na da casa
      assert has_element?(
               lv,
               ~s(#photo-grid a[href="/galeria/#{first.rkey}"] .photo-grid__zone-badge),
               "Praça"
             )

      refute has_element?(
               lv,
               ~s(#photo-grid a[href="/galeria/#{second.rkey}"] .photo-grid__zone-badge)
             )

      refute has_element?(lv, ".segmented")
    end

    test "a barra filtra a grade e preserva a aba", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first
    } do
      {:ok, _} = Ybira.publicar_file(scope, first.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria")

      lv |> element(~S(.gallery-zones__pill[href="/galeria?zona=casa"])) |> render_click()
      assert_patch(lv, ~p"/galeria?zona=casa")
      assert render(lv) =~ "segunda.jpg"
      refute render(lv) =~ "primeira.jpg"
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Grade")
      refute has_element?(lv, ".photo-grid__zone-badge")
      refute has_element?(lv, ".segmented")

      lv |> element(~S(.gallery-zones__pill[href="/galeria?zona=praca"])) |> render_click()
      assert_patch(lv, ~p"/galeria?zona=praca")
      assert render(lv) =~ "primeira.jpg"
      refute render(lv) =~ "segunda.jpg"
      refute has_element?(lv, ".photo-grid__zone-badge")

      assert has_element?(
               lv,
               ~S(.fab[href="/documentos/enviar?return_to=%2Fgaleria%3Fzona%3Dpraca"])
             )

      lv |> element(~S(.gallery-zones__pill[href="/galeria"])) |> render_click()
      assert_patch(lv, ~p"/galeria")
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Grade")

      assert has_element?(
               lv,
               ~s(#photo-grid a[href="/galeria/#{first.rkey}"] .photo-grid__zone-badge),
               "Praça"
             )
    end

    test "a linha do tempo filtra pela barra e preserva a aba", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first,
      second: second
    } do
      {:ok, _} = Ybira.publicar_file(scope, first.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria/linha-do-tempo")

      assert has_element?(
               lv,
               ~s(#timeline-groups a[href="/galeria/#{first.rkey}"] .photo-grid__zone-badge),
               "Praça"
             )

      refute has_element?(
               lv,
               ~s(#timeline-groups a[href="/galeria/#{second.rkey}"] .photo-grid__zone-badge)
             )

      refute has_element?(lv, ".segmented")

      lv
      |> element(~S(.gallery-zones__pill[href="/galeria/linha-do-tempo?zona=casa"]))
      |> render_click()

      assert_patch(lv, ~p"/galeria/linha-do-tempo?zona=casa")
      assert render(lv) =~ "segunda.jpg"
      refute render(lv) =~ "primeira.jpg"
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Linha do tempo")
      refute has_element?(lv, ".photo-grid__zone-badge")
      refute has_element?(lv, ".segmented")

      lv
      |> element(~S(.gallery-zones__pill[href="/galeria/linha-do-tempo?zona=praca"]))
      |> render_click()

      assert_patch(lv, ~p"/galeria/linha-do-tempo?zona=praca")
      assert render(lv) =~ "primeira.jpg"
      refute render(lv) =~ "segunda.jpg"
      refute has_element?(lv, ".photo-grid__zone-badge")
    end
  end

  describe "ações do visualizador" do
    test "não-dono em foto da praça vê baixar e detalhes, sem ações de dono", %{
      conn: conn,
      scope: scope,
      first: first
    } do
      {:ok, _} = Ybira.publicar_file(scope, first.rkey)
      outra = active_ava_fixture(scope.tekoa, %{username: "outra"})

      {:ok, lv, _html} = conn |> log_in(outra) |> live(~p"/galeria/#{first.rkey}")

      assert has_element?(lv, ~s(#viewer-download[href="/files/#{first.rkey}"][download]))
      assert has_element?(lv, ".viewer__header .viewer__zone--praca", "na praça")
      assert has_element?(lv, "#viewer-info-toggle")

      refute has_element?(lv, "#viewer-publish")
      refute has_element?(lv, "#viewer-unpublish")
      refute has_element?(lv, "#viewer-delete")

      lv |> element("#viewer-info-toggle") |> render_click()

      assert has_element?(lv, "#viewer-details")
      assert has_element?(lv, "#viewer-details .viewer__drawer-title", "primeira.jpg")

      assert has_element?(
               lv,
               ~s(#viewer-open-documents[href="/documentos/#{first.rkey}"]),
               "Abrir em Documentos"
             )
    end

    test "dono em Tudo publica e volta para a casa sem sair da foto", %{
      conn: conn,
      ava: ava,
      first: first
    } do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria/#{first.rkey}")

      assert has_element?(lv, "#viewer-publish")
      refute has_element?(lv, "#viewer-unpublish")
      assert has_element?(lv, ".viewer__zone--casa", "na casa")

      lv |> element("#viewer-publish") |> render_click()

      assert has_element?(lv, "#viewer-confirm-publish")
      assert has_element?(lv, "#viewer-confirm-publish .dialog__title", "Publicar na praça?")

      render_click(lv, "confirm_viewer_publish")

      assert render(lv) =~ "Publicado na praça."
      assert has_element?(lv, "#viewer-full-swap")
      assert has_element?(lv, ".viewer__zone--praca", "na praça")
      assert has_element?(lv, "#viewer-unpublish")
      refute has_element?(lv, "#viewer-publish")

      lv |> element("#viewer-unpublish") |> render_click()

      assert render(lv) =~ "Tirado da praça."
      assert has_element?(lv, ".viewer__zone--casa", "na casa")
      assert has_element?(lv, "#viewer-publish")
      refute has_element?(lv, "#viewer-unpublish")
    end

    test "dono filtrando a casa publica e avança para a próxima foto da casa", %{
      conn: conn,
      ava: ava,
      first: first,
      second: second
    } do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria?zona=casa")

      lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
      assert_patch(lv, ~p"/galeria/#{second.rkey}")

      render_click(lv, "ask_viewer_publish")
      render_click(lv, "confirm_viewer_publish")

      assert_patch(lv, ~p"/galeria/#{first.rkey}")
      assert has_element?(lv, ~S(img#viewer-full-swap[alt="primeira.jpg"]))
    end

    test "dono filtrando a casa e publicando a última foto fecha para a casa", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first,
      second: second
    } do
      {:ok, _} = Ybira.delete_file(scope, second.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria?zona=casa")

      lv |> element(~s(a[href="/galeria/#{first.rkey}"])) |> render_click()
      assert_patch(lv, ~p"/galeria/#{first.rkey}")

      render_click(lv, "ask_viewer_publish")
      render_click(lv, "confirm_viewer_publish")

      assert_patch(lv, ~p"/galeria?zona=casa")
      refute has_element?(lv, "#viewer")
    end

    test "dono filtrando a praça e tirando a última foto fecha para a praça", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first
    } do
      {:ok, _} = Ybira.publicar_file(scope, first.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria?zona=praca")

      lv |> element(~s(a[href="/galeria/#{first.rkey}"])) |> render_click()
      assert_patch(lv, ~p"/galeria/#{first.rkey}")

      render_click(lv, "viewer_unpublish")

      assert_patch(lv, ~p"/galeria?zona=praca")
      refute has_element?(lv, "#viewer")
    end

    test "dono remove pelo diálogo destrutivo, avança e fecha na última", %{
      conn: conn,
      ava: ava,
      first: first,
      second: second
    } do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria")

      lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
      assert_patch(lv, ~p"/galeria/#{second.rkey}")

      render_click(lv, "ask_viewer_delete")

      assert has_element?(lv, "#viewer-confirm-delete")
      assert has_element?(lv, "#viewer-confirm-delete .dialog__title", "Remover segunda.jpg?")

      assert has_element?(
               lv,
               "#viewer-confirm-delete .dialog__body",
               "O arquivo vai para a lixeira e some de vez depois de 30 dias."
             )

      render_click(lv, "confirm_viewer_delete")

      assert_patch(lv, ~p"/galeria/#{first.rkey}")
      assert has_element?(lv, ~S(img#viewer-full-swap[alt="primeira.jpg"]))
      assert render(lv) =~ "Arquivo movido para a lixeira."

      render_click(lv, "ask_viewer_delete")
      render_click(lv, "confirm_viewer_delete")

      assert_patch(lv, ~p"/galeria")
      refute has_element?(lv, "#viewer")
    end

    test "gaveta de detalhes abre e fecha, com metadados e link para Documentos", %{
      conn: conn,
      ava: ava,
      scope: scope,
      first: first
    } do
      metadata = %{"width" => 1280, "height" => 720}

      assert {:ok, %Photo{}} =
               Repo.with_tekoa(scope.tekoa.public_id, fn ->
                 %Photo{file_id: first.id}
                 |> Photo.changeset(%{metadata: metadata})
                 |> Repo.insert(
                   on_conflict: [
                     set: [
                       metadata: metadata,
                       updated_at: DateTime.truncate(DateTime.utc_now(), :second)
                     ]
                   ],
                   conflict_target: :file_id
                 )
               end)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria/#{first.rkey}")

      assert has_element?(lv, "#viewer-info-toggle")

      lv |> element("#viewer-info-toggle") |> render_click()

      assert has_element?(lv, "#viewer-details")
      assert has_element?(lv, "#viewer-details .viewer__drawer-title", "primeira.jpg")

      html = render(lv)
      assert html =~ "Tamanho"
      assert html =~ "817 B"
      assert html =~ "1280 x 720"

      assert has_element?(
               lv,
               ~s(#viewer-open-documents[href="/documentos/#{first.rkey}"]),
               "Abrir em Documentos"
             )

      lv |> element("#viewer-info-close") |> render_click()

      refute has_element?(lv, "#viewer-details")
    end

    test "filmstrip marca a foto ativa e troca direto ao clicar em outra", %{
      conn: conn,
      ava: ava,
      first: first,
      second: second
    } do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/galeria")

      lv |> element(~s(a[href="/galeria/#{second.rkey}"])) |> render_click()
      assert_patch(lv, ~p"/galeria/#{second.rkey}")

      assert has_element?(lv, "#viewer-filmstrip")

      assert has_element?(
               lv,
               ~s(#viewer-filmstrip a[href="/galeria/#{second.rkey}"].viewer__thumb--active[aria-current="true"])
             )

      refute has_element?(
               lv,
               ~s(#viewer-filmstrip a[href="/galeria/#{first.rkey}"].viewer__thumb--active)
             )

      lv |> element(~s(#viewer-filmstrip a[href="/galeria/#{first.rkey}"])) |> render_click()

      assert_patch(lv, ~p"/galeria/#{first.rkey}")

      assert has_element?(
               lv,
               ~s(#viewer-filmstrip a[href="/galeria/#{first.rkey}"].viewer__thumb--active[aria-current="true"])
             )

      refute has_element?(
               lv,
               ~s(#viewer-filmstrip a[href="/galeria/#{second.rkey}"].viewer__thumb--active)
             )
    end
  end

  # O formato do board ("4 de outubro"): mesma regra do group_title/1 da tela.
  defp dia_escrito(date) do
    meses = ~W(janeiro fevereiro março abril maio junho julho agosto setembro outubro novembro dezembro)
    "#{date.day} de #{Enum.at(meses, date.month - 1)}"
  end
end
