defmodule TainaWeb.LoginLiveTest do
  use TainaWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Taina.Fixtures

  @login_error "Não conseguimos entrar."

  test "instância virgem redireciona para o setup", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/setup"}}} = live(conn, ~p"/login")
  end

  test "quem já está logado vai direto para a home", %{conn: conn} do
    tekoa = tekoa_fixture()
    ava = active_ava_fixture(tekoa)

    assert {:error, {:redirect, %{to: "/"}}} = conn |> log_in(ava) |> live(~p"/login")
  end

  test "renderiza o form de login apontando para o POST /login", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, html} = live(conn, ~p"/login")

    assert html =~ "Entre com seu nome na nuvem da sua comunidade."
    assert html =~ "É com ele que você entra."
    refute has_element?(lv, "#flash-error")
    assert has_element?(lv, ".shell--auth--wide .login-wizard")
    assert has_element?(lv, ".login-wizard__header .auth-title", "Tainá")
    assert has_element?(lv, ".login-wizard__form form#login-form")
    assert has_element?(lv, "button.auth-link", "Esqueci minha senha")
    assert has_element?(lv, ".type-caption.text-muted", "ou")
    assert has_element?(lv, ~S(form[action="/login"]))
    assert has_element?(lv, ~S(input[name="username"]))
    assert has_element?(lv, ~S(input[name="password"]))
  end

  test "quem sai da home chega ao login sem aviso de erro", %{conn: conn} do
    tekoa_fixture()

    redirect_conn = get(conn, ~p"/")

    assert redirected_to(redirect_conn) == "/login"

    login_html = redirect_conn |> recycle() |> get(~p"/login") |> html_response(200)

    assert login_html =~ "Entre com seu nome na nuvem da sua comunidade."
    refute login_html =~ ~S(id="flash-error")

    {:ok, lv, _html} = live(conn, ~p"/login")
    refute has_element?(lv, "#flash-error")
  end

  test "sem o aviso de tamanho de senha no login (spec 6.5)", %{conn: conn} do
    tekoa_fixture()

    {:ok, _lv, html} = live(conn, ~p"/login")

    refute html =~ "Mínimo 8"
  end

  test "o nome de usuário continua preenchido após erro de senha", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, _html} = live(conn, ~p"/login?username=ana")

    assert has_element?(lv, ~S(input#login_username[value="ana"]))
  end

  test "o aviso de conexão insegura continua após o LiveView conectar", %{conn: conn} do
    tekoa_fixture()

    conn = %{conn | host: "192.168.0.10"}
    {:ok, lv, html} = live(conn, ~p"/login")

    assert html =~ "Esta conexão só fica protegida"
    assert render(lv) =~ "Esta conexão só fica protegida"
  end

  test "login que falhou acende o erro do campo da senha (board erro)", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, html} =
      conn
      |> init_test_session(%{})
      |> Phoenix.Controller.fetch_flash([])
      |> put_flash(:error, @login_error)
      |> live(~p"/login")

    # O flash do controller segue na casca e o board repete o aviso no campo;
    # o board `erro` não repete o subtítulo.
    assert html =~ @login_error
    assert html =~ "Confira a senha e tente de novo."
    assert has_element?(lv, ~S(.field--invalid input[name="password"]))
    assert has_element?(lv, ~S(#flash-error[phx-hook="FlashAutoDismiss"][data-timeout="7000"]))
    assert has_element?(lv, ".flash__dismiss")
    refute html =~ "Entre com seu nome na nuvem da sua comunidade."
  end

  test "aviso informativo usa auto-dismiss de 4s", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, html} =
      conn
      |> init_test_session(%{})
      |> Phoenix.Controller.fetch_flash([])
      |> put_flash(:info, "Aviso informativo.")
      |> live(~p"/login")

    assert html =~ "Aviso informativo."
    assert has_element?(lv, ~S(#flash-info[phx-hook="FlashAutoDismiss"][data-timeout="4000"]))
    assert html =~ "Entre com seu nome na nuvem da sua comunidade."
  end

  test "outro erro que cai no login (convite vencido) não acende o campo", %{conn: conn} do
    tekoa_fixture()

    expired = "Este convite expirou ou já foi usado. Peça um novo link a quem te convidou."

    {:ok, _lv, html} =
      conn
      |> init_test_session(%{})
      |> Phoenix.Controller.fetch_flash([])
      |> put_flash(:error, expired)
      |> live(~p"/login")

    assert html =~ expired
    refute html =~ "Confira a senha e tente de novo."
  end

  test "esqueci minha senha abre a explicação da recuperação mediada", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, _html} = live(conn, ~p"/login")

    html = lv |> element("button", "Esqueci minha senha") |> render_click()

    assert html =~ "O Tainá não usa e-mail."
  end

  test "tenho um convite leva ao /convite", %{conn: conn} do
    tekoa_fixture()

    {:ok, lv, _html} = live(conn, ~p"/login")

    assert {:error, {:live_redirect, %{to: "/convite"}}} =
             lv |> element("a", "Tenho um convite") |> render_click()
  end
end
