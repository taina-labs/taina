defmodule TainaWeb.Auth do
  @moduledoc """
  Cola de autenticação entre a sessão (cookie) e o `Taina.Scope` que todo
  context exige. Resolve quem está logado uma única vez e deixa o `:current_scope`
  pronto tanto para controllers/plugs (a conn) quanto para LiveViews (o socket).

  - `fetch_current_scope/2`, plug: assina `:current_scope` (um `Scope` ou `nil`).
  - `require_authenticated/2`, plug: barra requisições sem sessão.
  - `require_authenticated_json/2`, plug: responde 401 JSON sem sessão.
  - `on_mount/4`, callbacks de LiveView (`:mount_current_scope`,
    `:require_authenticated`).

  O scope carrega o Ava **e** a Tekoa (`Maraca.get_session_user/1` pré-carrega a
  Tekoa), então os contexts conseguem entrar em `Repo.with_tekoa/2` direto.

  Quem ainda não tem a tela de login (próximo PR de UI) é mandado para
  `/login`, referenciado por string de propósito, já que a rota nasce com a UI.
  """

  use TainaWeb, :verified_routes

  # `redirect/2` e `put_flash/3` existem tanto em `Phoenix.Controller` (conn)
  # quanto em `Phoenix.LiveView` (socket). Importamos só o lado da conn e
  # qualificamos o lado do socket para não ficar ambíguo.
  import Phoenix.Controller, only: [json: 2, put_flash: 3, redirect: 2]
  import Plug.Conn, only: [assign: 3, halt: 1, put_status: 2, send_resp: 3]

  alias Phoenix.Component
  alias Phoenix.LiveView
  alias Taina.Maraca
  alias Taina.Scope

  @login_path "/login"

  @doc """
  Plug: resolve a sessão e assina `:current_scope` (um `Taina.Scope` quando há
  login válido, senão `nil`). Não barra ninguém, só popula o scope.
  """
  def fetch_current_scope(conn, _opts) do
    assign(conn, :current_scope, scope_from(conn))
  end

  @doc """
  Escreve a sessão do `ava` na conn, renovando o id do cookie (barra session
  fixation). Usada pelos controllers de login, setup e aceite de convite,
  LiveView não escreve cookie, então todo nascimento de sessão passa por aqui.
  """
  def log_in(conn, ava) do
    session = Maraca.create_session(ava)

    conn
    |> Plug.Conn.configure_session(renew: true)
    |> then(fn conn ->
      Enum.reduce(session, conn, fn {key, value}, conn -> Plug.Conn.put_session(conn, key, value) end)
    end)
  end

  @doc """
  Callbacks de `on_mount` para LiveView:

    * `:mount_current_scope`, assina `:current_scope` (ou `nil`) e segue.
    * `:require_authenticated`, assina o scope e, sem login, redireciona para
      o login e interrompe a montagem.
  """
  def on_mount(:mount_current_scope, _params, session, socket) do
    {:cont, mount_current_scope(socket, session)}
  end

  def on_mount(:require_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope do
      {:cont, socket}
    else
      socket =
        socket
        |> LiveView.put_flash(:error, "Você precisa entrar para acessar esta página.")
        |> LiveView.redirect(to: @login_path)

      {:halt, socket}
    end
  end

  @doc """
  Plug: exige sessão autenticada. Sem `:current_scope`, redireciona para o login
  e interrompe o pipeline. Use depois de `fetch_current_scope/2`.
  """
  def require_authenticated(conn, _opts) do
    if conn.assigns[:current_scope] do
      conn
    else
      conn
      |> put_flash(:error, "Você precisa entrar para acessar esta página.")
      |> redirect(to: @login_path)
      |> halt()
    end
  end

  @doc "Plug: requires a session and replies with a JSON 401 when it is missing."
  def require_authenticated_json(conn, _opts) do
    if conn.assigns[:current_scope] do
      conn
    else
      conn
      |> put_status(401)
      |> json(%{
        code: "not_authenticated",
        message: "Sessão encerrada. Entre novamente para enviar arquivos."
      })
      |> halt()
    end
  end

  @doc """
  Plug: exige zelador. Morador e visitante veem 404, como se a página não
  existisse: o painel da máquina é de quem cuida dela, e o papel, não o
  ambiente, é o portão (RFC_003: zelador não tem autoridade sobre dados).
  """
  def require_zelador(conn, _opts) do
    scope = conn.assigns[:current_scope]

    if scope && Maraca.zelador?(scope.ava) do
      conn
    else
      conn
      |> send_resp(404, "")
      |> halt()
    end
  end

  # `assign_new` evita reconsultar o banco quando o LiveView remonta (HTTP ->
  # WebSocket) com a mesma sessão.
  defp mount_current_scope(socket, session) do
    Component.assign_new(socket, :current_scope, fn -> resolve_scope(session) end)
  end

  defp resolve_scope(conn_or_session) do
    case Maraca.get_session_user(conn_or_session) do
      {:ok, ava} -> Scope.for_ava(ava)
      {:error, :not_authenticated} -> nil
    end
  end

  defp scope_from(conn), do: resolve_scope(conn)
end
