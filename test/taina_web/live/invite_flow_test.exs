defmodule TainaWeb.InviteFlowTest do
  use TainaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  alias Taina.Maraca
  alias Taina.Repo

  setup do
    tekoa = tekoa_fixture()
    zelador = zelador_fixture(tekoa)
    %{tekoa: tekoa, zelador: zelador}
  end

  test "morador comum não acessa a tela de convite", %{conn: conn, tekoa: tekoa} do
    morador = active_ava_fixture(tekoa)

    assert {:error, {:redirect, %{to: "/"}}} = conn |> log_in(morador) |> live(~p"/moradores/convidar")
  end

  test "papel: RadioCards do board com o que cada papel pode", %{conn: conn, zelador: zelador} do
    {:ok, lv, html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    assert has_element?(lv, ~S(.page-header__back[href="/moradores"]))
    assert has_element?(lv, ".radio-card", "Morador")
    assert has_element?(lv, ".radio-card", "Zelador")
    assert html =~ "Vê a praça e ganha uma casa própria."
    assert html =~ "Cuida da máquina: disco, backups e convites. Para abrir uma casa, pede como todo mundo."
    assert has_element?(lv, ~S(#invite-form button[type="submit"]), "Criar convite")
    assert html =~ "Você cria convites só quando quiser. Dá para cancelar depois."
  end

  test "return_to válido volta para Conta e um valor externo volta para Moradores", %{
    conn: conn,
    zelador: zelador
  } do
    {:ok, conta_lv, _html} =
      conn |> log_in(zelador) |> live("/moradores/convidar?return_to=%2Fconta%3Faba%3Ddispositivos")

    assert has_element?(conta_lv, ~S(.page-header__back[href="/conta?aba=dispositivos"]))
    assert has_element?(conta_lv, ".page-header__back-label", "Conta")

    {:ok, moradores_lv, _html} =
      conn |> log_in(zelador) |> live("/moradores/convidar?return_to=https%3A%2F%2Fevil.example")

    assert has_element?(moradores_lv, ~S(.page-header__back[href="/moradores"]))
    refute render(moradores_lv) =~ "evil.example"
  end

  test "zelador gera convite com link + QR, sem e-mail", %{conn: conn, zelador: zelador} do
    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    html = lv |> element("#invite-form") |> render_submit(%{})

    assert html =~ "/convite/"
    assert html =~ "<svg"
    assert has_element?(lv, ".qr-card__link")
    assert html =~ "Copiar link"
    assert html =~ "Convite criado. Envie o link para a pessoa."
    assert html =~ "O convite vale por 7 dias."
  end

  test "aviso honesto quando o navegador não consegue copiar o link", %{conn: conn, zelador: zelador} do
    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    lv |> element("#invite-form") |> render_submit(%{})

    # O hook Clipboard cai aqui em origem insegura (http://taina.local, sem
    # navigator.clipboard). Antes este evento derrubava a LiveView.
    html = render_hook(lv, "copy_failed", %{})

    assert html =~ "Selecione o link e copie com a mão."
  end

  test "convite aceito vira conta logada, sem o campo de confirmar senha", %{
    conn: conn,
    zelador: zelador,
    tekoa: tekoa
  } do
    {:ok, %{token: token}} = Maraca.invite_user(zelador, tekoa)

    # a tela de aceite renderiza com o token na URL, uma senha só (o
    # "Mostrar" cobre a conferência, spec 6.5)
    {:ok, lv, html} = live(conn, ~p"/convite/#{token}")

    assert html =~ "Você recebeu um convite"
    assert html =~ tekoa.name
    assert html =~ "Sua casa é só sua"
    assert html =~ "A praça é de todos"

    {community_copy_position, _copy_length} = :binary.match(html, "A praça é de todos")
    {form_position, _form_length} = :binary.match(html, "id=\"invite-accept-form\"")
    assert community_copy_position < form_position

    refute html =~ "account[password_confirmation]"
    assert has_element?(lv, ~S(a[href="/login"]), "Entrar")

    # o POST cria a conta e entra
    conn =
      post(conn, ~p"/convite/#{token}", %{
        "account" => %{
          "username" => "joao",
          "display_name" => "João Mendes",
          "password" => "frase-longa-segura"
        }
      })

    assert redirected_to(conn) == ~p"/"
    assert get_session(conn, :ava_id)
  end

  test "token inválido no aceite volta para o login com aviso", %{conn: conn} do
    conn =
      post(conn, ~p"/convite/token-invalido", %{
        "account" => %{
          "username" => "joao",
          "password" => "frase-longa-segura"
        }
      })

    assert redirected_to(conn) == ~p"/login"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "expirou"
  end

  test "token desconhecido mostra o cartão de convite inválido em vez do formulário", %{conn: conn} do
    {:ok, lv, html} = live(conn, ~p"/convite/nao-existe")

    # O board "Convite / expirado" é um cartão de erro com a saída para o
    # login embaixo.
    assert html =~ "Este convite não é mais válido."
    assert has_element?(lv, ~S(.error-card))
    assert has_element?(lv, ~S(a[href="/login"]), "Voltar para entrar")
    refute html =~ "Criar conta"
  end

  test "o cartão vencido oferece falar com quem cuida, sem corpo inventado", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/convite/nao-existe")

    assert has_element?(lv, ".error-card button", "Falar com quem cuida")

    lv |> element(".error-card button", "Falar com quem cuida") |> render_click()

    assert render(lv) =~ "Quem cuida da sua comunidade gera um convite novo"
  end

  test "o Voltar do cartão leva para o login", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/convite/nao-existe")

    assert {:error, {:live_redirect, %{to: "/login"}}} =
             lv |> element(~S(.error-card button), "Voltar") |> render_click()
  end

  test "convite expirado mostra o estado de beco sem saída antes de preencher o formulário", %{
    conn: conn,
    zelador: zelador,
    tekoa: tekoa
  } do
    {:ok, %{ava: invited, token: token}} = Maraca.invite_user(zelador, tekoa)

    eight_days_ago = DateTime.shift(DateTime.utc_now(), day: -8)

    Repo.with_tekoa(tekoa.public_id, fn ->
      {:ok,
       invited
       |> Ecto.Changeset.change(invite_sent_at: DateTime.truncate(eight_days_ago, :second))
       |> Repo.update!()}
    end)

    {:ok, _lv, html} = live(conn, ~p"/convite/#{token}")

    assert html =~ "Este convite não é mais válido."
    assert html =~ "Voltar para entrar"
    refute html =~ "account[password]"
  end

  test "modo grupo mostra o formulário coletivo com limite padrão", %{conn: conn, zelador: zelador} do
    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    assert has_element?(lv, "#invite-mode-individual", "Uma pessoa")
    assert has_element?(lv, "#invite-mode-group", "Grupo")
    refute has_element?(lv, "#group-invite-form")

    lv |> element("#invite-mode-group") |> render_click()

    assert has_element?(lv, "#group-invite-form")
    assert has_element?(lv, ~S(#group-invite-form input#group_invite_max_uses[value="5"]))

    assert render(lv) =~
             "Todo mundo entra como morador. Se precisar, dá para promover alguém a zelador depois em Moradores."
  end

  test "limite fora da faixa mostra erro e não gera convite", %{conn: conn, zelador: zelador} do
    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    lv |> element("#invite-mode-group") |> render_click()

    for max_uses <- ["1", "31"] do
      change =
        lv
        |> element("#group-invite-form")
        |> render_change(%{"group_invite" => %{"label" => "", "max_uses" => max_uses}})

      assert change =~ "Escolha um número entre 2 e 30."

      submit =
        lv
        |> element("#group-invite-form")
        |> render_submit(%{"group_invite" => %{"label" => "", "max_uses" => max_uses}})

      assert submit =~ "Escolha um número entre 2 e 30."
      refute has_element?(lv, ".qr-card")
    end
  end

  test "zelador cria convite coletivo com rótulo, limite e QR", %{conn: conn, zelador: zelador} do
    {:ok, lv, _html} = conn |> log_in(zelador) |> live(~p"/moradores/convidar")

    lv |> element("#invite-mode-group") |> render_click()

    html =
      lv
      |> element("#group-invite-form")
      |> render_submit(%{"group_invite" => %{"label" => "Grupo de teste", "max_uses" => "2"}})

    assert html =~ "Grupo de teste"
    assert html =~ "Até 2 pessoas podem entrar com este link. Vale por 7 dias."
    assert html =~ "Convite coletivo criado. Compartilhe o link com o grupo."
    assert html =~ "Criar outro convite"
    assert has_element?(lv, ".qr-card")
    assert has_element?(lv, "#share-invite")
    assert html =~ "/convite/"
  end

  test "convite coletivo aceita duas contas e recusa a terceira", %{
    conn: conn,
    tekoa: tekoa,
    zelador: zelador
  } do
    {:ok, %{token: token}} = Maraca.create_group_invite(zelador, tekoa, label: "Grupo de teste", max_uses: 2)

    first =
      post(conn, ~p"/convite/#{token}", %{
        "account" => %{
          "username" => "ana",
          "display_name" => "Ana",
          "password" => "frase-longa-segura"
        }
      })

    assert redirected_to(first) == ~p"/"
    assert get_session(first, :ava_id)

    second =
      post(conn, ~p"/convite/#{token}", %{
        "account" => %{
          "username" => "bia",
          "display_name" => "Bia",
          "password" => "frase-longa-segura"
        }
      })

    assert redirected_to(second) == ~p"/"
    assert get_session(second, :ava_id)

    conn =
      post(conn, ~p"/convite/#{token}", %{
        "account" => %{
          "username" => "caio",
          "display_name" => "Caio",
          "password" => "frase-longa-segura"
        }
      })

    assert redirected_to(conn) == ~p"/login"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "expirou"

    assert html_response(get(conn, ~p"/convite/#{token}"), 200) =~ "Este convite não é mais válido."
  end
end
