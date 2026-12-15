defmodule Taina.Maraca.Auth do
  @moduledoc "Authentication, login throttling, sessions, and password reset."

  alias Taina.Maraca.Devices
  alias Taina.Maraca.Events
  alias Taina.Maraca.Members
  alias Taina.RateLimit
  alias Taina.Repo
  alias Taina.Scope
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Policy
  alias Ypy.Maraca.Store, as: KernelStore
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId

  require Logger

  @login_rate_scale_ms 60_000
  @login_rate_limit 5

  @doc "Login por username e senha, com rate limit de forca bruta (fluxo do produto)."
  def authenticate(username, password, %Tekoa{} = tekoa) do
    username = Ypy.Handle.normalize(to_string(username))
    key = login_rate_key(tekoa, username)

    if login_rate_exceeded?(key) do
      {:error, :rate_limited}
    else
      case do_authenticate(username, password, tekoa) do
        {:ok, ava} -> {:ok, ava}
        {:error, _reason} = error -> record_login_failure(key, error)
      end
    end
  end

  def create_session(%Ava{} = ava) do
    %{ava_id: ava.public_id, tekoa_id: tekoa_public_id(ava), papel: ava.papel}
  end

  def destroy_session(%Plug.Conn{} = conn) do
    conn
    |> Plug.Conn.clear_session()
    |> Plug.Conn.configure_session(drop: true)
  end

  def get_session_user(%Plug.Conn{} = conn) do
    conn |> Plug.Conn.get_session(:ava_id) |> resolve_session_ava()
  end

  # LiveView `on_mount` recebe o mapa de sessao (chaves string), nao a conn.
  def get_session_user(%{"ava_id" => ava_id}), do: resolve_session_ava(ava_id)

  def get_session_user(_session), do: {:error, :not_authenticated}

  @doc """
  O zelador gera o link de redefinicao de um morador: o token cru volta para
  o chamador montar a URL (a entrega e o canal sao do produto).
  """
  def mint_reset_link(%Ypy.Scope{} = scope, %Ava{} = member) do
    if Members.zelador?(scope.ava) do
      mint_reset_link_zelador(scope, member)
    else
      {:error, :unauthorized}
    end
  end

  # Nome social do Ava para as frases do mural: nome de exibicao quando existe,
  # senao o nome de usuario. Convite pendente (sem nome ainda) cai em nil e o
  # mural decide o que mostrar.
  defp ava_name(%Ava{} = ava), do: ava.display_name || ava.username

  defp ava_name(_other), do: nil

  defp change_password(%Ypy.Scope{} = scope, current_password, new_password, key) do
    Repo.with_scope(scope, fn ->
      with {:ok, ava} <- fetch_member(scope, scope.ava.public_id),
           :ok <- current_password_ok?(ava, current_password, key) do
        new_password_changeset(ava, new_password)
      end
    end)
  end

  # Falha de credencial e um erro so: quem troca a propria senha nao distingue
  # "senha errada" de conta desativada (conta desativada nem chega logada). A
  # conferencia errada queima a janela do login, como um login errado.
  defp current_password_ok?(ava, current_password, key) do
    case verify_credentials(ava, current_password) do
      {:ok, _ava} -> :ok
      {:error, _reason} -> record_login_failure(key, {:error, :invalid_credentials})
    end
  end

  defp do_authenticate(username, password, %Tekoa{} = tekoa) do
    case Repo.with_tekoa(tekoa.public_id, fn ->
           {:ok, KernelStore.get_ava_por_username(Repo, tekoa.id, username)}
         end) do
      {:ok, result} -> verify_credentials(result, password)
      {:error, _reason} = error -> error
    end
  end

  defp fetch_member(scope, public_id) do
    # O public_id do kernel e estrito (12 caracteres do alfabeto): id
    # malformado de URL/params nao chega a ser query, responde not_found.
    if PublicId.valid?(public_id) do
      case Repo.get_by(Ava, public_id: public_id, tekoa_id: scope.tekoa.id) do
        nil -> {:error, :not_found}
        %Ava{} = ava -> {:ok, ava}
      end
    else
      {:error, :not_found}
    end
  end

  # So as falhas contam para a janela: lemos a contagem sem incrementar, entao
  # uma senha correta nunca a queima (login/logout/login nao tranca ninguem).
  # Acima do limite recusamos antes do bcrypt, blindando a CPU contra forca
  # bruta. Conta inexistente compartilha a janela do username (nao vaza existencia).
  defp login_rate_exceeded?(key) do
    RateLimit.get(key, @login_rate_scale_ms) >= @login_rate_limit
  end

  defp login_rate_key(%Tekoa{} = tekoa, username), do: "login:#{tekoa.public_id}:#{username}"

  # O scope da conta que resetou vem do id, fora do contexto. Revogar os
  # aparelhos e melhor esforco depois que a senha nova ja foi gravada.
  defp maybe_revoke_reset_devices(%Ava{} = ava) do
    case Repo.with_system(fn -> {:ok, Repo.get!(Tekoa, ava.tekoa_id, skip_tekoa_id: true)} end) do
      {:ok, %Tekoa{} = tekoa} ->
        _ = Devices.revoke_other_devices(Scope.new(ava, tekoa), except: nil)

      {:error, reason} ->
        Logger.warning(
          "Maraca: falha ao resolver comunidade para revogar aparelhos apos reset",
          reason: inspect(reason)
        )
    end

    :ok
  end

  # A senha nova segue pelo changeset do kernel. Cliente baguncado (JSON sem
  # tipo) nao chega ao Ecto com valor que nao e texto: volta no mesmo
  # contrato de uma senha que viola a regra (changeset com erro no campo).
  defp new_password_changeset(%Ava{} = ava, password) when is_binary(password) do
    Repo.update(Ava.reset_changeset(ava, %{password: password}))
  end

  defp new_password_changeset(%Ava{} = ava, _password) do
    {:error, ava |> Ava.reset_changeset(%{}) |> Ecto.Changeset.add_error(:password, "is invalid")}
  end

  defp mint_reset_token(%Ypy.Scope{} = scope, %Ava{} = member, raw_token) do
    case Repo.get_by(Ava, public_id: member.public_id, tekoa_id: scope.tekoa.id) do
      nil ->
        {:error, :not_found}

      %Ava{} = ava ->
        with {:ok, updated_ava} <-
               Repo.update(
                 Ava.reset_request_changeset(ava, %{
                   reset_token_hash: hash_token(raw_token),
                   reset_sent_at: agora()
                 })
               ) do
          {:ok, %{ava: updated_ava, token: raw_token}}
        end
    end
  end

  defp mint_reset_link_zelador(%Ypy.Scope{} = scope, %Ava{} = member) do
    raw_token = generate_token()

    with {:ok, %{ava: with_token, token: token}} <-
           Repo.with_scope(scope, fn -> mint_reset_token(scope, member, raw_token) end) do
      Events.record_event(scope, :reset_link_created, %{"member" => ava_name(with_token)})
      {:ok, %{ava: with_token, token: token}}
    end
  end

  defp record_login_failure(key, error) do
    _ = RateLimit.hit(key, @login_rate_scale_ms, @login_rate_limit)
    error
  end

  defp reset_password_for_ava(%Ava{} = ava, new_password) do
    case Repo.with_tekoa(tekoa_public_id(ava), fn ->
           Repo.update(Ava.reset_changeset(ava, %{password: new_password}))
         end) do
      {:ok, updated_ava} ->
        # Trocou a senha no caminho do reset, derruba os aparelhos: quem pediu
        # o reset nao tem aparelho de chamada (o link veio do zelador ou do
        # shell), entao todos caem.
        maybe_revoke_reset_devices(ava)
        {:ok, updated_ava}

      {:error, _reason} = error ->
        error
    end
  end

  # Revalida a cada request/mount: uma conta desativada pelo zelador deixa de
  # resolver, entao a sessao ainda aberta cai no proximo acesso. Consulta de
  # sistema: roda antes de haver contexto, no request que o proprio contexto constroi.
  defp resolve_session_ava(public_id) when is_binary(public_id) do
    Repo.with_system_read(fn ->
      case Repo.get_by(Ava, [public_id: public_id], skip_tekoa_id: true) do
        %Ava{deactivated_at: nil} = ava ->
          tekoa = Repo.get!(Tekoa, ava.tekoa_id, skip_tekoa_id: true)
          {:ok, %{ava | tekoa: tekoa}}

        _ ->
          {:error, :not_authenticated}
      end
    end)
  end

  defp resolve_session_ava(_public_id), do: {:error, :not_authenticated}

  defp find_by_token(hash_field, token) when is_binary(token) do
    # Consulta de sistema: usada no aceite/reset, antes de haver contexto --
    # a busca e justamente o que constroi o contexto.
    # A database failure must not be reported as an invalid invitation or reset link.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, ava} =
      Repo.with_system_read(fn ->
        {:ok, Repo.get_by(Ava, [{hash_field, hash_token(token)}], skip_tekoa_id: true)}
      end)

    ava
  end

  defp find_by_token(_hash_field, _token), do: nil

  defp tekoa_public_id(%Ava{tekoa: %Tekoa{public_id: public_id}}), do: public_id

  defp tekoa_public_id(%Ava{tekoa_id: tekoa_id}) do
    # Consulta de sistema: resolve o public_id da Tekoa antes de abrir o
    # contexto (o contexto e justamente este public_id).
    # The Tekoa is required to open its tenant context; a lookup failure must surface.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, public_id} =
      Repo.with_system(fn ->
        {:ok, Repo.get!(Tekoa, tekoa_id, skip_tekoa_id: true).public_id}
      end)

    public_id
  end

  defp generate_token, do: Nanoid.generate(32)

  # Hash SHA256 do token cru, o mesmo formato consultado por find_by_token/2.
  defp hash_token(raw_token) do
    :sha256 |> :crypto.hash(raw_token) |> Base.encode64(padding: false)
  end

  defp agora, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp verify_credentials(nil, _password) do
    Bcrypt.no_user_verify()
    {:error, :invalid_credentials}
  end

  # Convite ainda nao aceito: sem senha definida, nao ha o que verificar.
  defp verify_credentials(%Ava{deactivated_at: nil, password_hash: nil}, _password) do
    Bcrypt.no_user_verify()
    {:error, :invalid_credentials}
  end

  # Falha de credencial e um erro so: quem troca a propria senha nao distingue
  # "senha errada" de conta desativada (conta desativada nem chega logada).
  # Valor que nao e texto (JSON sem tipo) nao chega ao bcrypt, que levantaria:
  # o contrato e o de senha errada, com o no-op do bcrypt pelo meio.
  defp verify_credentials(%Ava{deactivated_at: nil}, password) when not is_binary(password) do
    Bcrypt.no_user_verify()
    {:error, :invalid_credentials}
  end

  defp verify_credentials(%Ava{deactivated_at: nil} = ava, password) do
    if Bcrypt.verify_pass(password, ava.password_hash) do
      {:ok, ava}
    else
      {:error, :invalid_credentials}
    end
  end

  # Conta desativada pelo zelador: bloqueia login mesmo com senha correta.
  defp verify_credentials(%Ava{}, _password) do
    Bcrypt.no_user_verify()
    {:error, :account_deactivated}
  end

  @doc """
  A troca da propria senha (self-service): confere a senha atual pelo mesmo
  caminho do login (bcrypt, com o MESMO rate limit de forca bruta) e grava a
  nova pelo changeset do kernel, que valida, hashea e queima qualquer link de
  reset pendente. Nao revoga aparelhos: quem sabe qual aparelho fez a chamada
  (o endpoint da API) que cuide dos outros, com `revoke_other_devices/2`.
  """
  def update_password(%Ypy.Scope{} = scope, current_password, new_password) do
    key = login_rate_key(scope.tekoa, scope.ava.username)

    if login_rate_exceeded?(key) do
      {:error, :rate_limited}
    else
      change_password(scope, current_password, new_password, key)
    end
  end

  @doc """
  Consulta um link de redefinicao sem consumi-lo. Retorna :ok enquanto o link
  vale e :invalid quando expirou ou nao existe.
  """
  def reset_status(token) do
    case find_by_token(:reset_token_hash, token) do
      %Ava{} = ava ->
        if Policy.reset_expired?(ava.reset_sent_at, DateTime.utc_now()), do: :invalid, else: :ok

      _ ->
        :invalid
    end
  end

  @doc """
  Redefine a senha usando o token. Uma senha invalida retorna o changeset; um
  token ausente ou expirado retorna {:error, :invalid_token}.
  """
  def reset_password(reset_token, new_password) do
    with %Ava{} = ava <- find_by_token(:reset_token_hash, reset_token),
         false <- Policy.reset_expired?(ava.reset_sent_at, DateTime.utc_now()) do
      reset_password_for_ava(ava, new_password)
    else
      # O changeset da senha nova segue do jeito que era: a tela do reset
      # aponta o campo (aqui nao existe "senha curta vira link invalido").
      {:error, %Ecto.Changeset{}} = changeset ->
        changeset

      _ ->
        {:error, :invalid_token}
    end
  end
end
