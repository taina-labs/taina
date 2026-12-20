defmodule Taina.Maraca.Members do
  @moduledoc "Member lifecycle, roles, quotas, and zelador checks."

  import Ecto.Query

  alias Taina.Keys
  alias Taina.Maraca.Events
  alias Taina.Repo
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Policy
  alias Ypy.Maraca.Store, as: KernelStore
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId

  @doc "Indica se a conta esta ativa."
  def activated?(%Ava{} = ava), do: Ava.active?(ava)

  @doc """
  Cria a Tekoa e o zelador dela, com a chave que assina a cadeia. A trava de
  uma-Tekoa-por-box e do banco (indice unico `single_tekoa_enforcement`,
  RFC_006 D11); a checagem adiantada evita o erro feio, e fica na mesma
  transacao para duas inicializacoes concorrentes nao passarem ambas.

  O `domain` (a identidade `did:web` da Tekoa) vem nos attrs quando quem
  instala declara o endereco da caixa; sem ele, o default do spike vale
  (`tekoa.local`) ate o wizard de setup coletar o endereco.
  """
  def bootstrap(tekoa_attrs, zelador_attrs) do
    tekoa_attrs = Map.put_new(tekoa_attrs, :domain, "tekoa.local")

    Repo.with_system(fn ->
      if Repo.exists?(Tekoa, skip_tekoa_id: true) do
        {:error, :already_bootstrapped}
      else
        create_tekoa_with_zelador(tekoa_attrs, zelador_attrs)
      end
    end)
  end

  @doc "A caixa ja tem Tekoa? Consulta de sistema: roda antes de haver contexto."
  def bootstrapped? do
    # A repository failure must not look like an unbootstrapped box.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, exists?} = Repo.with_system(fn -> {:ok, Repo.exists?(Tekoa, skip_tekoa_id: true)} end)

    exists?
  end

  def count_members(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      {:ok,
       Repo.aggregate(
         from(a in Ava,
           where: a.tekoa_id == ^scope.tekoa.id and not is_nil(a.activated_at) and is_nil(a.deactivated_at)
         ),
         :count
       )}
    end)
  end

  @doc "Desativar e fluxo do produto: o kernel guarda o substantivo, aqui o rito."
  def deactivate_member(%Ypy.Scope{} = scope, member_public_id) do
    with :ok <- ensure_zelador(scope) do
      result = Repo.with_scope(scope, fn -> do_deactivate(scope, member_public_id) end)

      with {:ok, member} <- result do
        Events.record_event(scope, :member_deactivated, %{"member" => ava_name(member)})
      end

      result
    end
  end

  @doc "Um morador pelo id publico, dentro da Tekoa."
  def get_member(%Ypy.Scope{} = scope, member_public_id) do
    Repo.with_scope(scope, fn -> fetch_member(scope, member_public_id) end)
  end

  @doc "A Tekoa da caixa (una por construcao, RFC_006 D11)."
  def get_tekoa do
    Repo.with_system(fn ->
      case Repo.one(Tekoa, skip_tekoa_id: true) do
        %Tekoa{} = tekoa -> {:ok, tekoa}
        nil -> {:error, :not_bootstrapped}
      end
    end)
  end

  def list_members(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      members =
        from(a in Ava,
          where: a.tekoa_id == ^scope.tekoa.id,
          order_by: [asc: fragment("CASE WHEN ? = 'zelador' THEN 0 ELSE 1 END", a.papel), asc: a.inserted_at]
        )

      {:ok, Repo.all(members)}
    end)
  end

  @doc "O papel de morador, sem dever de zeladoria."
  def morador?(%Ava{papel: papel}), do: Policy.morador?(papel)

  # Serialize concurrent deactivations and role downgrades. SQLite has no row
  # lock, so the box write lock makes the second transaction reread the count
  # after the first commit. Only active zeladores count; pending invitations do not.
  defp active_zelador_count(scope) do
    Repo.aggregate(
      from(a in Ava,
        where:
          a.tekoa_id == ^scope.tekoa.id and a.papel == :zelador and
            is_nil(a.deactivated_at) and not is_nil(a.activated_at)
      ),
      :count
    )
  end

  # Nome social do Ava para as frases do mural: nome de exibicao quando existe,
  # senao o nome de usuario. Convite pendente (sem nome ainda) cai em nil e o
  # mural decide o que mostrar.
  defp ava_name(%Ava{} = ava), do: ava.display_name || ava.username

  defp ava_name(_other), do: nil

  defp create_tekoa_with_zelador(tekoa_attrs, zelador_attrs) do
    with {:ok, tekoa} <- Repo.insert(Tekoa.changeset(%Tekoa{}, tekoa_attrs)),
         :ok <- Keys.mint(Repo, tekoa.id),
         {:ok, ava} <- insert_bootstrap_zelador(tekoa, zelador_attrs) do
      {:ok, %{tekoa: tekoa, ava: ava}}
    end
  end

  defp deactivate_if_allowed(scope, %Ava{deactivated_at: nil} = member) do
    if last_active_zelador?(scope, member) do
      {:error, :last_zelador}
    else
      Repo.update(Ava.deactivation_changeset(member, agora()))
    end
  end

  defp deactivate_if_allowed(_scope, %Ava{} = member), do: {:ok, member}

  defp do_deactivate(scope, public_id) do
    with {:ok, member} <- fetch_member(scope, public_id) do
      deactivate_if_allowed(scope, member)
    end
  end

  defp do_reactivate(scope, public_id) do
    with {:ok, member} <- fetch_member(scope, public_id) do
      Repo.update(Ava.deactivation_changeset(member, nil))
    end
  end

  defp ensure_zelador(%Ypy.Scope{ava: ava}) do
    if zelador?(ava), do: :ok, else: {:error, :unauthorized}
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

  # The kernel changeset accepts username, display_name, and password. The
  # bootstrap role is assigned here.
  defp insert_bootstrap_zelador(%Tekoa{} = tekoa, attrs) do
    %Ava{tekoa_id: tekoa.id}
    |> Ava.accept_changeset(Map.take(attrs, [:username, :display_name, :password]))
    |> Ecto.Changeset.change(papel: :zelador)
    |> Repo.insert()
  end

  defp last_active_zelador?(scope, %Ava{papel: :zelador, deactivated_at: nil}), do: active_zelador_count(scope) == 1

  defp last_active_zelador?(_scope, %Ava{}), do: false

  defp mudar_cota(%Ypy.Scope{} = scope, quota_bytes) do
    case KernelStore.get_tekoa(Repo, scope.tekoa.id) do
      %Tekoa{} = tekoa -> Repo.update(Tekoa.changeset(tekoa, %{storage_quota_bytes: quota_bytes}))
      nil -> {:error, :not_found}
    end
  end

  defp agora, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc "Reativa a conta de um morador, desde que a pessoa que chama seja zeladora."
  def reactivate_member(%Ypy.Scope{} = scope, member_public_id) do
    with :ok <- ensure_zelador(scope) do
      result = Repo.with_scope(scope, fn -> do_reactivate(scope, member_public_id) end)

      with {:ok, member} <- result do
        Events.record_event(scope, :member_reactivated, %{"member" => ava_name(member)})
      end

      result
    end
  end

  @doc "Atualiza o nome de exibicao da propria conta, sem ruido no mural."
  def update_display_name(%Ypy.Scope{} = scope, display_name) when is_binary(display_name) or is_nil(display_name) do
    Repo.with_scope(scope, fn ->
      case Repo.one(from(a in Ava, where: a.tekoa_id == ^scope.tekoa.id and a.id == ^scope.ava.id)) do
        nil ->
          {:error, :not_found}

        %Ava{} = ava ->
          ava
          |> Ava.display_name_changeset(display_name)
          |> Repo.update()
      end
    end)
  end

  @doc """
  A troca de papel e verbo do kernel (`Ypy.Maraca.mudar_papel/5`): guarda de
  zelador, protecao da ultima zeladoria e a entrada na cadeia sao dela.
  """
  def update_member_role(%Ypy.Scope{} = scope, member_public_id, papel) do
    case ensure_zelador(scope) do
      :ok -> update_member_role_in_scope(scope, member_public_id, papel)
      {:error, :unauthorized} -> {:error, :not_authorized}
    end
  end

  defp update_member_role_in_scope(scope, member_public_id, papel) do
    Repo.with_scope(scope, fn ->
      with {:ok, member} <- fetch_member(scope, member_public_id) do
        Ypy.Maraca.mudar_papel(Repo, Keys.new(), scope, member, papel)
      end
    end)
  end

  # Cota `nil` = disco inteiro, sem limite (spec 11.3/6.4, "Usar o disco
  # inteiro"): o changeset da Tekoa ja aceita (validacao pula nil).
  def update_tekoa_quota(%Ypy.Scope{} = scope, quota_bytes) when is_integer(quota_bytes) or is_nil(quota_bytes) do
    if zelador?(scope.ava) do
      update_tekoa_quota_for_zelador(scope, quota_bytes)
    else
      {:error, :unauthorized}
    end
  end

  defp update_tekoa_quota_for_zelador(scope, quota_bytes) do
    result = Repo.with_scope(scope, fn -> mudar_cota(scope, quota_bytes) end)
    record_quota_change(scope, quota_bytes, result)
    result
  end

  defp record_quota_change(scope, quota_bytes, {:ok, _tekoa}) do
    Events.record_event(scope, :quota_changed, %{
      "from" => scope.tekoa.storage_quota_bytes,
      "to" => quota_bytes
    })
  end

  defp record_quota_change(_scope, _quota_bytes, _result), do: :ok

  # O predicado puro e do kernel (`Ypy.Maraca.Policy`); aqui so extrai o papel.
  @doc "O papel de quem cuida da maquina, sem autoridade sobre os dados."
  def zelador?(%Ava{papel: papel}), do: Policy.zelador?(papel)
end
