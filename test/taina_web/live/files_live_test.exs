defmodule TainaWeb.FilesLiveTest do
  use TainaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Taina.Scope
  alias Taina.Ybira

  setup do
    tekoa = tekoa_fixture()
    ava = active_ava_fixture(tekoa)
    %{scope: Scope.new(ava, tekoa), ava: ava}
  end

  # --- boards "Praca / padrao" (M, Web movel, Web 768) e "Casa / padrao" ---

  describe "zonas como abas" do
    test "a rota da praça lista só a praça, com a contagem e o remetente", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      outra = active_ava_fixture(scope.tekoa, %{username: "joao", display_name: "João"})
      {:ok, casa} = Ybira.upload(scope, tmp_upload_fixture("oi", "minha-casa.txt"))
      {:ok, meu} = Ybira.upload(scope, tmp_upload_fixture("oi", "meu-na-praca.txt"))
      {:ok, _} = Ybira.publicar_file(scope, meu.rkey)
      {:ok, dela} = Ybira.upload(Scope.new(outra, scope.tekoa), tmp_upload_fixture("oi", "dela.txt"))
      {:ok, _} = Ybira.publicar_file(Scope.new(outra, scope.tekoa), dela.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      assert html =~ "2 itens na praça"
      assert html =~ meu.nome
      assert html =~ "enviado por você"
      assert html =~ dela.nome
      assert html =~ "enviado por João"
      refute html =~ casa.nome

      # a zona é a aba: Praça acesa, sem seletor de zona na tela
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Praça")
      refute has_element?(lv, ".segmented")
      # sem badge de zona por linha (a aba inteira já é a zona)
      refute html =~ "Todos veem"
    end

    test "a rota da casa lista só a casa, com a linha de ensino do board", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, casa} = Ybira.upload(scope, tmp_upload_fixture("oi", "minha-casa.txt"))
      {:ok, praca} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-praca.txt"))
      {:ok, _} = Ybira.publicar_file(scope, praca.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos")

      assert html =~ casa.nome
      refute html =~ praca.nome
      assert html =~ "Só você vê o que está na casa."
      assert html =~ "só você"
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Casa")
      assert has_element?(lv, ~S(.service-tab-bar__item[href="/documentos/praca"]), "Praça")
      refute has_element?(lv, ".breadcrumb")

      {:ok, alias_lv, _alias_html} = conn |> log_in(ava) |> live(~p"/documentos/casa")
      assert has_element?(alias_lv, ~S(.service-tab-bar__item[aria-current="page"]), "Casa")
    end

    test "a zona da raiz é filtrada antes da paginação", %{scope: scope} do
      {:ok, public_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-praca.txt"))
      {:ok, _} = Ybira.publicar_file(scope, public_file.rkey)
      {:ok, _private_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-casa.txt"))

      assert {:ok, %{files: [listed], next_cursor: nil}} =
               Ybira.list_folder_contents(scope, nil, zona: :praca, limit: 1)

      assert listed.rkey == public_file.rkey
    end
  end

  describe "ordenação" do
    test "as pílulas de ordem aparecem só com mais de um item", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")
      refute has_element?(lv, "#files-sort")

      {:ok, _one} = Ybira.upload(scope, tmp_upload_fixture("um", "um.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")
      refute has_element?(lv, "#files-sort")

      {:ok, _two} = Ybira.upload(scope, tmp_upload_fixture("dois", "dois.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")

      assert has_element?(lv, "#files-sort")
      assert has_element?(lv, "#files-sort-recentes", "Recentes")
      assert has_element?(lv, "#files-sort-nome", "Nome")
      assert has_element?(lv, "#files-sort-tamanho", "Tamanho")
      refute has_element?(lv, ".segmented")
    end

    test "ordena por nome sem diferenciar maiúsculas", %{conn: conn, scope: scope, ava: ava} do
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("b", "banana.txt"))
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("a", "Abacate.txt"))

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")

      lv |> element("#files-sort-nome") |> render_click()
      assert_patch(lv, ~p"/documentos?ordem=nome")

      assert has_element?(lv, ~S(#files-sort-nome[aria-current="true"]))
      assert_ordered(render(lv), "Abacate.txt", "banana.txt")
    end

    test "ordena por tamanho, maiores primeiro", %{conn: conn, scope: scope, ava: ava} do
      {:ok, big} = Ybira.upload(scope, tmp_upload_fixture("conteudo bem maior", "grande.txt"))
      {:ok, small} = Ybira.upload(scope, tmp_upload_fixture("x", "pequeno.txt"))

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos")

      lv |> element("#files-sort-tamanho") |> render_click()
      assert_patch(lv, ~p"/documentos?ordem=tamanho")

      assert_ordered(render(lv), big.nome, small.nome)
    end

    test "ordena dentro da pasta e preserva a rota", %{conn: conn, scope: scope, ava: ava} do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("b", "banana.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("a", "Abacate.txt"), folder_rkey: folder.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      lv |> element("#files-sort-nome") |> render_click()
      assert_patch(lv, ~p"/documentos/pasta/#{folder.rkey}?ordem=nome")

      assert_ordered(render(lv), "Abacate.txt", "banana.txt")
    end
  end

  # --- board "Praca / pasta" (M e Web) ---

  describe "pasta" do
    test "mostra o título da pasta com a contagem de arquivos e o dia", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("oi", "marco.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("oi", "abril.txt"), folder_rkey: folder.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      assert html =~ "2 arquivos"
      assert html =~ "atualizados hoje"
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Casa")
      # pasta de primeiro nível: o voltar aponta a raiz da zona, palavra padrão
      assert has_element?(lv, ".service-header__back-label", "Início")
    end

    test "a pasta com arquivos oferece Baixar (.zip) no cabeçalho", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("oi", "marco.txt"), folder_rkey: folder.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      assert has_element?(
               lv,
               ~s(#folder-download-zip[href="/files/folder/#{folder.rkey}/zip"][download]),
               "Baixar (.zip)"
             )
    end

    test "a linha da pasta diz quantos itens ela tem (board: Pasta, 4 itens)", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("oi", "marco.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.upload(scope, tmp_upload_fixture("oi", "abril.txt"), folder_rkey: folder.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      assert has_element?(lv, ".list-row--folder", "Atas")
      assert has_element?(lv, ".list-row--folder .list-row__meta", "Pasta, 2 itens")
    end

    test "pasta aninhada: o voltar aponta o parente pelo nome e a migalha nasce na zona", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, raiz} = Ybira.create_folder(scope, %{name: "Raiz"})
      {:ok, folha} = Ybira.create_folder(scope, %{name: "Folha", parent_rkey: raiz.rkey})

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folha.rkey}")

      assert has_element?(lv, ".service-header__back-label", "Raiz")

      # desktop: migalha enraizada na zona ("Casa > Raiz > Folha")
      assert has_element?(lv, ~S(.breadcrumb a[href="/documentos"]), "Casa")
      assert has_element?(lv, ~s(.breadcrumb a[href="/documentos/pasta/#{raiz.rkey}"]), "Raiz")
      assert has_element?(lv, ".breadcrumb .breadcrumb__current", "Folha")

      assert {:error, {:live_redirect, %{to: to}}} =
               lv |> element(".service-header__back") |> render_click()

      assert to == "/documentos/pasta/#{raiz.rkey}"
    end

    test "pasta da praça abre na aba praça, com o conteúdo dela", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Comunitárias"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "cartaz.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.publicar_folder(scope, folder.rkey)
      {:ok, _} = Ybira.publicar_file(scope, file.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      assert html =~ file.nome
      assert has_element?(lv, ~S(.service-tab-bar__item[aria-current="page"]), "Praça")
      refute html =~ "A pasta nasce na sua casa"
    end

    test "arquivo publicado continua visível dentro da pasta da casa", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Documentos"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "estatuto.txt"), folder_rkey: folder.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      lv
      |> element(~s(button[phx-click*="zona"][phx-click*="#{file.rkey}"]))
      |> render_click()

      assert render(lv) =~ "Publicado na praça."
      assert render(lv) =~ file.nome
      assert {:ok, updated} = Ybira.get_file(scope, file.rkey)
      assert updated.zona == :praca
    end

    test "publicar uma pasta publica os itens dela após confirmação", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      outra = active_ava_fixture(scope.tekoa, %{username: "outra"})
      other_scope = Scope.new(outra, scope.tekoa)
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Comunitárias"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "Atas", parent_rkey: folder.rkey})
      {:ok, top_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "estatuto.txt"), folder_rkey: folder.rkey)
      {:ok, child_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "ata.txt"), folder_rkey: child.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="zona"][phx-click*="#{folder.rkey}"]))
      |> render_click()

      assert has_element?(lv, "#confirm-remove", "Publicar pasta e conteúdo na praça?")
      lv |> element("#confirm-remove button", "Publicar tudo") |> render_click()

      assert render(lv) =~ "Publicado na praça."
      assert {:ok, public_folder} = Ybira.get_folder(other_scope, folder.rkey)
      assert public_folder.zona == :praca

      assert {:ok, %{folders: [public_child], files: [public_file]}} =
               Ybira.list_folder_contents(other_scope, folder.rkey)

      assert public_child.zona == :praca
      assert public_file.rkey == top_file.rkey
      assert {:ok, %{files: [public_child_file]}} = Ybira.list_folder_contents(other_scope, child.rkey)
      assert public_child_file.rkey == child_file.rkey
      assert public_child_file.zona == :praca
    end

    test "pasta na casa de outro morador volta ao início com o aviso", %{conn: conn, scope: scope, ava: ava} do
      outra = active_ava_fixture(scope.tekoa, %{username: "outra"})
      {:ok, folder} = Ybira.create_folder(Scope.new(outra, scope.tekoa), %{name: "Rascunhos"})

      assert {:error, {_kind, %{to: to}}} =
               conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      assert to == "/documentos"
    end
  end

  # --- boards "Praca / vazio" e "Casa / vazio" ---

  describe "estados vazios" do
    test "a praça vazia não tem botão de enviar (publicar é um ato explícito)", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, _casa} = Ybira.upload(scope, tmp_upload_fixture("oi", "so-casa.txt"))

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      assert html =~ "A praça está vazia"
      assert html =~ "Quando alguém publicar um arquivo na praça, ele aparece aqui para toda a comunidade."
      refute has_element?(lv, "a", "Enviar um arquivo")
    end

    test "a casa vazia oferece o envio como ação primária", %{conn: conn, ava: ava} do
      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      assert html =~ "Sua casa está vazia"
      assert html =~ "Envie um arquivo. Ele fica só com você até você publicar na praça."
      assert has_element?(lv, "a", "Enviar um arquivo")
    end
  end

  # --- boards "Overlay / Sheet acoes" e "Overlay / Dialog remover" ---

  describe "ações de linha" do
    test "o menu da casa oferece Abrir, Baixar, Publicar na praça, Mover, Renomear e Remover", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "estatuto.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      for label <- ["Abrir", "Baixar", "Publicar na praça", "Mover", "Renomear", "Remover"] do
        assert has_element?(lv, ~s(#item-file-#{file.rkey}-panel), label)
      end

      assert has_element?(lv, ~s(#item-file-#{file.rkey}-panel a[href="/files/#{file.rkey}"][download]), "Baixar")

      assert has_element?(lv, ~s(#item-file-#{file.rkey}), "Ações do arquivo")
    end

    test "o menu da pasta oferece Abrir e Baixar (.zip)", %{conn: conn, scope: scope, ava: ava} do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      assert has_element?(lv, ~s(#item-folder-#{folder.rkey}-panel), "Abrir")
      assert has_element?(lv, ~s(#item-folder-#{folder.rkey}-panel), "Baixar (.zip)")

      assert has_element?(
               lv,
               ~s(#item-folder-#{folder.rkey}-panel a[href="/files/folder/#{folder.rkey}/zip"][download]),
               "Baixar (.zip)"
             )
    end

    test "o menu da praça troca a ação de zona: Voltar para a casa, não Publicar", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "comunicado.txt"))
      {:ok, _} = Ybira.publicar_file(scope, file.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      assert has_element?(lv, ~s(#item-file-#{file.rkey}-panel), "Voltar para a casa")
      refute has_element?(lv, ~s(#item-file-#{file.rkey}-panel), "Publicar na praça")
    end

    test "item alheio só oferece Abrir e Baixar: o servidor recusa o resto", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      outra = active_ava_fixture(scope.tekoa, %{username: "outra"})
      {:ok, file} = Ybira.upload(Scope.new(outra, scope.tekoa), tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(Scope.new(outra, scope.tekoa), file.rkey)

      {:ok, lv, html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      assert html =~ file.nome
      assert has_element?(lv, ~s(#item-file-#{file.rkey}-panel), "Abrir")
      assert has_element?(lv, ~s(#item-file-#{file.rkey}-panel), "Baixar")

      for label <- ["Publicar na praça", "Mover", "Renomear", "Remover"] do
        refute has_element?(lv, ~s(#item-file-#{file.rkey}-panel), label)
      end
    end

    test "publicar do menu move o arquivo para a praça", %{conn: conn, scope: scope, ava: ava} do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "estatuto.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="zona"][phx-click*="#{file.rkey}"]))
      |> render_click()

      assert render(lv) =~ "Publicado na praça."
      assert {:ok, updated} = Ybira.get_file(scope, file.rkey)
      assert updated.zona == :praca

      {:ok, _lv, praca_html} = conn |> log_in(ava) |> live(~p"/documentos/praca")
      assert praca_html =~ file.nome
    end

    test "tirar da praça devolve o arquivo para a casa", %{conn: conn, scope: scope, ava: ava} do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "comunicado.txt"))
      {:ok, _} = Ybira.publicar_file(scope, file.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      lv
      |> element(~s(button[phx-click*="zona"][phx-click*="#{file.rkey}"]))
      |> render_click()

      assert render(lv) =~ "Tirado da praça."
      assert {:ok, updated} = Ybira.get_file(scope, file.rkey)
      assert updated.zona == :casa
    end

    test "erro ao publicar mostra flash e não quebra", %{conn: conn, scope: scope, ava: ava} do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "doc.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      # remove o arquivo por baixo dos panos: publicar_file devolve {:error, :not_found}
      {:ok, _} = Ybira.delete_file(scope, file.rkey)

      assert render_click(element(lv, ~s(button[phx-click*="zona"][phx-click*="#{file.rkey}"]))) =~
               "Não foi possível publicar na praça."
    end

    test "Remover abre o diálogo destrutivo e manda para a lixeira", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "velho.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="ask_delete"][phx-click*="#{file.rkey}"]))
      |> render_click()

      # diálogo destrutivo do board: título com o nome e a cópia dos 30 dias
      assert has_element?(lv, ~S(#confirm-remove.dialog .dialog__title), "Remover velho.txt?")

      assert has_element?(
               lv,
               ~S(#confirm-remove .dialog__body),
               "O arquivo vai para a lixeira e some de vez depois de 30 dias."
             )

      lv |> element(~S(#confirm-remove button[phx-click="confirm_delete"])) |> render_click()

      refute render(lv) =~ "velho.txt"
      assert {:ok, %{items: [trashed]}} = Ybira.list_trash(scope)
      assert trashed.id == file.id
    end
  end

  describe "seleção múltipla" do
    test "selecionar item de outra pessoa mostra o aviso de dono", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      other_scope = scope.tekoa |> active_ava_fixture(%{username: "outra"}) |> Scope.new(scope.tekoa)
      {:ok, file} = Ybira.upload(other_scope, tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(other_scope, file.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      html = render_click(lv, "toggle_selection", %{"kind" => "file", "id" => file.rkey})

      assert html =~ "Só dá para selecionar itens seus."
    end

    test "em mistura na praça, o item alheio ganha espaçador sem checkbox", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      other_scope = scope.tekoa |> active_ava_fixture(%{username: "outra"}) |> Scope.new(scope.tekoa)

      {:ok, own_folder} = Ybira.create_folder(scope, %{name: "Minhas atas"})
      {:ok, _} = Ybira.publicar_folder(scope, own_folder.rkey)
      {:ok, own_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "meu.txt"))
      {:ok, _} = Ybira.publicar_file(scope, own_file.rkey)

      {:ok, other_folder} =
        Ybira.create_folder(other_scope, %{name: "Atas da outra"})

      {:ok, _} = Ybira.publicar_folder(other_scope, other_folder.rkey)
      {:ok, other_file} = Ybira.upload(other_scope, tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(other_scope, other_file.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      assert has_element?(lv, "#files-#{own_file.id} input.selection-checkbox")
      assert has_element?(lv, "#files-#{other_file.id} .selection-checkbox__spacer")
      refute has_element?(lv, "#files-#{other_file.id} input.selection-checkbox")

      other_folder_row = lv |> element(".list-row--folder", "Atas da outra") |> render()
      assert other_folder_row =~ "selection-checkbox__spacer"
      refute other_folder_row =~ ~S(type="checkbox")
    end

    test "sem nenhum item próprio, a praça não reserva margem de seleção", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      other_scope = scope.tekoa |> active_ava_fixture(%{username: "outra"}) |> Scope.new(scope.tekoa)
      {:ok, file} = Ybira.upload(other_scope, tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(other_scope, file.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      refute has_element?(lv, ".selection-checkbox__spacer")
      refute has_element?(lv, ".selection-checkbox")
    end

    test "a seleção de arquivos e pastas monta o formulário de download em pacote", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "estatuto.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      refute has_element?(lv, "#batch-download-form")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{file.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="folder"][phx-value-id="#{folder.rkey}"])) |> render_click()

      assert has_element?(lv, "#batch-download-form", "Baixar (.zip)")

      assert has_element?(
               lv,
               ~s(#batch-download-form input[name="files[]"][value="#{file.rkey}"])
             )

      assert has_element?(
               lv,
               ~s(#batch-download-form input[name="folders[]"][value="#{folder.rkey}"])
             )

      assert has_element?(lv, ~S(#batch-download-form button[type="submit"]), "Baixar (.zip)")
    end

    test "move vários arquivos para a mesma pasta", %{conn: conn, scope: scope, ava: ava} do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Destino"})
      {:ok, first} = Ybira.upload(scope, tmp_upload_fixture("um", "um.txt"))
      {:ok, second} = Ybira.upload(scope, tmp_upload_fixture("dois", "dois.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{first.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{second.rkey}"])) |> render_click()

      assert has_element?(lv, "#files-selection-toolbar", "2 itens selecionados")

      lv |> element("button[phx-click=open_move_selected]") |> render_click()

      lv
      |> element(~s(button[phx-click*="move_selected"][phx-click*="#{folder.rkey}"]))
      |> render_click()

      assert {:ok, %{files: moved}} = Ybira.list_folder_contents(scope, folder.rkey)
      assert moved |> Enum.map(& &1.rkey) |> Enum.sort() == Enum.sort([first.rkey, second.rkey])
      assert render(lv) =~ "2 itens movidos."
    end

    test "removes selected files and folders into the trash", %{conn: conn, scope: scope, ava: ava} do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Arquivo antigo"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("solto", "solto.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv |> element(~s(input[phx-value-kind="folder"][phx-value-id="#{folder.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{file.rkey}"])) |> render_click()
      lv |> element("button[phx-click=ask_delete_selected]") |> render_click()

      assert has_element?(lv, "#confirm-remove .dialog__title", "Remover 2 itens?")

      lv |> element("#confirm-remove button[phx-click=confirm_delete_selected]") |> render_click()

      assert render(lv) =~ "2 itens enviados para a lixeira."
      assert {:ok, %{items: [trashed_file]}} = Ybira.list_trash(scope)
      assert trashed_file.rkey == file.rkey
      assert {:ok, trashed_folders} = Ybira.list_trash_folders(scope)
      assert Enum.any?(trashed_folders, &(&1.rkey == folder.rkey))
    end

    test "publica em lote os arquivos selecionados da casa", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, first} = Ybira.upload(scope, tmp_upload_fixture("um", "um.txt"))
      {:ok, second} = Ybira.upload(scope, tmp_upload_fixture("dois", "dois.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{first.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{second.rkey}"])) |> render_click()

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=ask_publish_selected]",
               "Publicar na praça"
             )

      refute has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=unpublish_selected]"
             )

      lv |> element("#files-selection-toolbar button[phx-click=ask_publish_selected]") |> render_click()

      assert has_element?(lv, "#confirm-remove .dialog__title", "Publicar 2 itens na praça?")
      assert has_element?(lv, "#confirm-remove button", "Deixar na casa")
      assert has_element?(lv, "#confirm-remove button", "Publicar")
      assert render(lv) =~ "Você pode voltar para a casa depois."

      lv |> element("#confirm-remove button[phx-click=confirm_publish_selected]") |> render_click()

      assert render(lv) =~ "2 itens publicados na praça."
      assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, first.rkey)
      assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, second.rkey)
    end

    test "aviso de publicação em lote menciona o conteúdo das pastas", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "ata.txt"), folder_rkey: folder.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(input[phx-value-kind="folder"][phx-value-id="#{folder.rkey}"]))
      |> render_click()

      lv |> element("#files-selection-toolbar button[phx-click=ask_publish_selected]") |> render_click()

      assert has_element?(lv, "#confirm-remove .dialog__title", "Publicar 1 item na praça?")
      assert render(lv) =~ "As pastas selecionadas também publicam tudo o que está dentro delas."

      lv |> element("#confirm-remove button[phx-click=confirm_publish_selected]") |> render_click()

      assert render(lv) =~ "1 item publicado na praça."
      assert {:ok, %{zona: :praca}} = Ybira.get_folder(scope, folder.rkey)
      assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, file.rkey)
    end

    test "tira em lote os itens selecionados da praça", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-praca.txt"))
      {:ok, _} = Ybira.publicar_file(scope, file.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{file.rkey}"])) |> render_click()

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=unpublish_selected]",
               "Voltar para a casa"
             )

      refute has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=ask_publish_selected]"
             )

      lv |> element("#files-selection-toolbar button[phx-click=unpublish_selected]") |> render_click()

      assert render(lv) =~ "1 item tirado da praça."
      assert {:ok, %{zona: :casa}} = Ybira.get_file(scope, file.rkey)
    end

    test "dentro da pasta, publicar em lote age só nos itens da casa", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Misturada"})
      {:ok, casa_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-casa.txt"), folder_rkey: folder.rkey)
      {:ok, praca_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-praca.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.publicar_file(scope, praca_file.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{casa_file.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{praca_file.rkey}"])) |> render_click()

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=ask_publish_selected]"
             )

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=unpublish_selected]"
             )

      lv |> element("#files-selection-toolbar button[phx-click=ask_publish_selected]") |> render_click()

      assert has_element?(lv, "#confirm-remove .dialog__title", "Publicar 1 item na praça?")

      lv |> element("#confirm-remove button[phx-click=confirm_publish_selected]") |> render_click()

      assert render(lv) =~ "1 item publicado na praça."
      assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, casa_file.rkey)
      assert {:ok, %{zona: :praca}} = Ybira.get_file(scope, praca_file.rkey)
    end

    test "dentro da pasta, tirar da praça em lote age só nos itens da praça", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      {:ok, folder} = Ybira.create_folder(scope, %{name: "Misturada"})
      {:ok, casa_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-casa.txt"), folder_rkey: folder.rkey)
      {:ok, praca_file} = Ybira.upload(scope, tmp_upload_fixture("oi", "na-praca.txt"), folder_rkey: folder.rkey)
      {:ok, _} = Ybira.publicar_file(scope, praca_file.rkey)
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/pasta/#{folder.rkey}")

      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{casa_file.rkey}"])) |> render_click()
      lv |> element(~s(input[phx-value-kind="file"][phx-value-id="#{praca_file.rkey}"])) |> render_click()

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=ask_publish_selected]"
             )

      assert has_element?(
               lv,
               "#files-selection-toolbar button[phx-click=unpublish_selected]"
             )

      lv |> element("#files-selection-toolbar button[phx-click=unpublish_selected]") |> render_click()

      assert render(lv) =~ "1 item tirado da praça."
      assert {:ok, %{zona: :casa}} = Ybira.get_file(scope, casa_file.rkey)
      assert {:ok, %{zona: :casa}} = Ybira.get_file(scope, praca_file.rkey)
    end
  end

  # --- fluxos de domínio preservados ---

  describe "fluxos preservados" do
    test "renomear arquivo de outra pessoa mostra o aviso de dono", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      other_scope = scope.tekoa |> active_ava_fixture(%{username: "outra"}) |> Scope.new(scope.tekoa)
      {:ok, file} = Ybira.upload(other_scope, tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(other_scope, file.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      render_click(lv, "open_rename", %{"kind" => "file", "id" => file.rkey, "name" => file.nome})

      html = render_submit(lv, "rename_item", %{"folder" => %{"name" => "tentativa.txt"}})

      assert html =~ "Só quem guardou este item pode renomear."
    end

    test "mover arquivo de outra pessoa mostra o aviso de dono", %{
      conn: conn,
      scope: scope,
      ava: ava
    } do
      other_scope = scope.tekoa |> active_ava_fixture(%{username: "outra"}) |> Scope.new(scope.tekoa)
      {:ok, file} = Ybira.upload(other_scope, tmp_upload_fixture("oi", "da-outra.txt"))
      {:ok, _} = Ybira.publicar_file(other_scope, file.rkey)

      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/praca")

      html =
        render_click(lv, "move_item", %{"kind" => "file", "id" => file.rkey, "target" => ""})

      assert html =~ "Só quem guardou este item pode mover."
    end

    test "cria pasta pelo modal", %{conn: conn, ava: ava} do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv |> element("button[phx-value-modal=new-folder]") |> render_click()

      assert has_element?(
               lv,
               ~S(#new-folder-modal .dialog__panel[aria-labelledby="new-folder-modal-title"] h2#new-folder-modal-title)
             )

      lv |> form("#new-folder-modal form") |> render_submit(%{"folder" => %{"name" => "Vídeos"}})

      assert render(lv) =~ "Vídeos"
    end

    test "renomeia arquivo pelo menu", %{conn: conn, scope: scope, ava: ava} do
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "rascunho.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="open_rename"][phx-click*="#{file.rkey}"]))
      |> render_click()

      lv |> form("#rename-modal form") |> render_submit(%{"folder" => %{"name" => "definitivo.txt"}})

      html = render(lv)
      assert html =~ "definitivo.txt"
      refute html =~ "rascunho.txt"
    end

    test "rename confirmation without an open target does not crash", %{conn: conn, ava: ava} do
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      html = render_submit(lv, "rename_item", %{"folder" => %{"name" => "ignored.txt"}})

      refute html =~ "ignored.txt"
    end

    test "move arquivo pelo seletor de pastas", %{conn: conn, scope: scope, ava: ava} do
      {:ok, destino} = Ybira.create_folder(scope, %{name: "Destino"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("oi", "solto.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="open_move"][phx-click*="#{file.rkey}"]))
      |> render_click()

      lv
      |> element(~s(button[phx-click*="move_item"][phx-click*="#{destino.rkey}"]))
      |> render_click()

      assert render(lv) =~ "Movido."
      assert {:ok, %{files: [movido]}} = Ybira.list_folder_contents(scope, destino.rkey)
      assert movido.id == file.id
    end

    test "move destinations follow the folder tree", %{conn: conn, scope: scope, ava: ava} do
      {:ok, parent} = Ybira.create_folder(scope, %{name: "Documentos"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "Atas", parent_rkey: parent.rkey})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("ata", "ata.txt"))
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="open_move"][phx-click*="#{file.rkey}"]))
      |> render_click()

      assert has_element?(lv, "#move-modal .move-tree__node > .list-row", "Documentos")
      assert has_element?(lv, "#move-modal .move-tree--nested .move-tree__node > .list-row", "Atas")

      lv
      |> element(~s(button[phx-click*="move_item"][phx-click*="#{child.rkey}"]))
      |> render_click()

      assert {:ok, %{files: [moved]}} = Ybira.list_folder_contents(scope, child.rkey)
      assert moved.rkey == file.rkey
    end

    test "folder move tree omits the source and its descendants", %{conn: conn, scope: scope, ava: ava} do
      {:ok, parent} = Ybira.create_folder(scope, %{name: "Pai"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "Filha", parent_rkey: parent.rkey})
      {:ok, other} = Ybira.create_folder(scope, %{name: "Destino"})
      {:ok, lv, _html} = conn |> log_in(ava) |> live(~p"/documentos/casa")

      lv
      |> element(~s(button[phx-click*="open_move"][phx-click*="#{parent.rkey}"]))
      |> render_click()

      refute has_element?(lv, "#move-modal .move-tree__node > .list-row", "Pai")
      refute has_element?(lv, "#move-modal .move-tree__node > .list-row", "Filha")
      assert has_element?(lv, "#move-modal .move-tree__node > .list-row", "Destino")
      assert {:ok, _} = Ybira.get_folder(scope, other.rkey)
      assert {:ok, _} = Ybira.get_folder(scope, child.rkey)
    end
  end

  defp assert_ordered(html, first, second) do
    assert position_of(html, first) < position_of(html, second)
  end

  defp position_of(html, text) do
    {position, _length} = :binary.match(html, text)
    position
  end
end
