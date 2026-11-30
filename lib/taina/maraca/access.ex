defmodule Taina.Maraca.Access do
  @moduledoc "Access requests, grants, resource authorization, and names."

  import Ecto.Query

  alias Taina.Keys
  alias Taina.Repo
  alias Taina.Scope
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Concessao
  alias Ypy.Maraca.Pedido
  alias Ypy.Maraca.Store, as: KernelStore
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder

  @kernel_tipos ["ypy.file.v0", "ypy.folder.v0"]

  @doc "Resolve nomes de arquivos e pastas ligados a pedidos e concessoes da tela de acesso."
  def access_resource_names(%Ypy.Scope{} = scope, requests, grants) when is_list(requests) and is_list(grants) do
    request_ids = record_ids(requests)
    grant_ids = record_ids(grants)

    Repo.with_scope(scope, fn ->
      resources = request_resource_refs(scope, request_ids) ++ grant_resource_refs(scope, grant_ids)
      {:ok, resources |> resource_names(scope) |> Map.new()}
    end)
  end

  @doc "Aprova o pedido pendente e cria a concessao correspondente."
  def aprovar(%Ypy.Scope{} = scope, %Pedido{} = pedido) do
    with {:ok, %{concessao: concessao, pedinte_pid: pedinte_pid}} <-
           Repo.with_scope(scope, fn -> aprovar_na_tekoa(scope, pedido) end) do
      notify(pedinte_pid, {:access_request_approved, concessao})
      {:ok, concessao}
    end
  end

  @doc """
  Pode `ava` agir sobre o recurso? A leitura segue a regra das duas zonas do
  kernel (praca OU dono OU concessao, RFC_003 D2); escrever e apagar sao do
  dono (a concessao do kernel e sempre de leitura).
  """
  def authorize?(%Ava{} = ava, action, tipo, rkey)
      when is_atom(action) and is_binary(tipo) and is_binary(rkey) and tipo in @kernel_tipos do
    case Repo.with_tekoa(tekoa_public_id(ava), fn ->
           scope = Scope.new(ava, Repo.get!(Tekoa, ava.tekoa_id))

           {:ok,
            cond do
              action == :read -> Ypy.Ybira.readable?(Repo, scope, tipo, rkey)
              Ypy.Ybira.owner?(Repo, scope.tekoa.id, tipo, rkey, ava.id) -> true
              true -> false
            end}
         end) do
      {:ok, authorized?} -> authorized?
      {:error, _reason} -> false
    end
  end

  def authorize?(_ava, _action, _tipo, _rkey), do: false

  @doc """
  A regra de leitura sobre um recurso resolvido pelo rkey, delegada ao kernel
  (`Ypy.Ybira.readable?/4`): casa alheia sem concessao nao passa, e o zelador
  nao tem atalho.
  """
  def can_read?(%Ypy.Scope{} = scope, tipo, rkey) when tipo in @kernel_tipos do
    Ypy.Ybira.readable?(Repo, scope, tipo, rkey)
  end

  @doc "Abre a propria casa para um leitor (kernel: `Ypy.Maraca.conceder/6`)."
  def conceder(%Ypy.Scope{} = scope, tipo, rkey, %Ava{} = leitor) do
    Repo.with_scope(scope, fn ->
      Ypy.Maraca.conceder(Repo, Keys.new(), scope, tipo, rkey, leitor)
    end)
  end

  @doc """
  As concessoes ainda em pe que o morador concedeu (com o leitor): as da
  secao "Ja liberados". Revogadas saem da tela (o rito delas fica registrado
  na cadeia; o kernel lista de todos os status).
  """
  def concessoes_concedidas(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      concessoes =
        Repo
        |> Ypy.Maraca.concessoes_concedidas(scope)
        |> Enum.reject(& &1.revogada_em)
        |> Repo.preload(:leitor)

      {:ok, concessoes}
    end)
  end

  @doc "Um pedido de acesso pelo id publico, dentro da Tekoa."
  def get_pedido(%Ypy.Scope{} = scope, pedido_public_id) do
    if PublicId.valid?(pedido_public_id) do
      Repo.with_scope(scope, fn -> fetch_pedido(scope, pedido_public_id) end)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Pedidos feitos por `scope.ava` ja decididos (aprovados ou recusados), para a
  secao "Ja decididos" da tela de Pedidos nao deixar o pedido sumir sem
  explicacao (RFC_003: sem resultado silencioso). Ordena pela ultima decisao.
  """
  def list_my_recent_decisions(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      active_grants =
        from(c in Concessao,
          where: c.tekoa_id == ^scope.tekoa.id and c.leitor_id == ^scope.ava.id and is_nil(c.revogada_em),
          select: {c.dono_id, c.tipo, c.recurso}
        )
        # Tuple projection; no associations are read.
        # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
        |> Repo.all()
        |> MapSet.new()

      decisions =
        from(p in Pedido,
          where: p.tekoa_id == ^scope.tekoa.id,
          where: p.pedinte_id == ^scope.ava.id,
          where: p.status != :pendente,
          order_by: [desc: p.decidido_em]
        )
        |> preload(:dono)
        |> Repo.all()
        |> active_decisions(active_grants)

      {:ok, decisions}
    end)
  end

  @doc """
  Os pedidos que `scope.ava` recusou na propria casa, para a secao decidida
  da tela de Pedidos mostrar a recusa ao dono tambem ("Marina teve o acesso
  recusado", board). Os aprovados nao entram aqui: eles ja aparecem como
  concessao (`concessoes_concedidas/1`), e repetir seria contar duas vezes.
  """
  def list_owner_recent_refusals(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      refusals =
        from(p in Pedido,
          where: p.tekoa_id == ^scope.tekoa.id,
          where: p.dono_id == ^scope.ava.id,
          where: p.status == :negado,
          order_by: [desc: p.decidido_em]
        )
        |> preload(:pedinte)
        |> Repo.all()

      {:ok, refusals}
    end)
  end

  @doc "Nega o pedido pendente. Nada muda de visibilidade, o pedido registra."
  def negar(%Ypy.Scope{} = scope, %Pedido{} = pedido) do
    with {:ok, %{pedido: pedido, pedinte_pid: pedinte_pid}} <-
           Repo.with_scope(scope, fn -> negar_na_tekoa(scope, pedido) end) do
      notify(pedinte_pid, {:access_request_denied, pedido})
      {:ok, pedido}
    end
  end

  defp active_decisions(decisions, active_grants) do
    latest_approved =
      decisions
      |> Enum.filter(fn decision ->
        decision.status == :aprovado and MapSet.member?(active_grants, decision_key(decision))
      end)
      |> Enum.group_by(&decision_key/1)
      |> Map.new(fn {key, rows} -> {key, Enum.max_by(rows, & &1.decidido_em).id} end)

    Enum.filter(decisions, fn
      %Pedido{status: :negado} -> true
      %Pedido{status: :aprovado} = decision -> Map.get(latest_approved, decision_key(decision)) == decision.id
      _pending -> false
    end)
  end

  defp aprovar_na_tekoa(%Ypy.Scope{} = scope, %Pedido{} = pedido) do
    with {:ok, %{pedido: pedido, concessao: concessao}} <-
           Ypy.Maraca.aprovar(Repo, Keys.new(), scope, pedido) do
      {:ok, %{concessao: concessao, pedinte_pid: ava_public_id(scope.tekoa.id, pedido.pedinte_id)}}
    end
  end

  defp ava_public_id(tekoa_id, ava_id) do
    case KernelStore.get_ava(Repo, tekoa_id, ava_id) do
      %Ava{public_id: public_id} -> public_id
      nil -> nil
    end
  end

  defp decision_key(%Pedido{dono_id: dono_id, tipo: tipo, recurso: recurso}), do: {dono_id, tipo, recurso}

  defp fetch_pedido(%Ypy.Scope{} = scope, pedido_public_id) do
    case Repo.get_by(Pedido, public_id: pedido_public_id, tekoa_id: scope.tekoa.id) do
      nil -> {:error, :not_found}
      %Pedido{} = pedido -> {:ok, pedido}
    end
  end

  defp file_names(_scope, []), do: []

  defp file_names(scope, rkeys) do
    Repo.all(
      from(f in File,
        where: f.tekoa_id == ^scope.tekoa.id and is_nil(f.apagado_em) and f.rkey in ^rkeys,
        select: {{"ypy.file.v0", f.rkey}, f.nome}
      )
    )
  end

  defp folder_names(_scope, []), do: []

  defp folder_names(scope, rkeys) do
    Repo.all(
      from(f in Folder,
        where: f.tekoa_id == ^scope.tekoa.id and is_nil(f.apagado_em) and f.rkey in ^rkeys,
        select: {{"ypy.folder.v0", f.rkey}, f.nome}
      )
    )
  end

  defp grant_resource_refs(_scope, []), do: []

  defp grant_resource_refs(scope, ids) do
    Repo.all(
      from(c in Concessao,
        where:
          c.tekoa_id == ^scope.tekoa.id and c.id in ^ids and
            (c.leitor_id == ^scope.ava.id or c.dono_id == ^scope.ava.id),
        select: {c.tipo, c.recurso}
      )
    )
  end

  @doc """
  Os pedidos ainda sem decisao que o morador fez (com o dono de quem espera).
  Os ja decididos saem daqui para a secao "Ja decididos" da tela de Pedidos
  (`list_my_recent_decisions/1`) e nao voltam como pendentes: o kernel lista de
  todos os status, o produto separa as secoes da tela.
  """
  def pedidos_enviados(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      pedidos =
        Repo
        |> Ypy.Maraca.pedidos_enviados(scope)
        |> Repo.preload(:dono)
        |> Enum.filter(&(&1.status == :pendente))

      {:ok, pedidos}
    end)
  end

  @doc "Os pedidos pendentes que o morador recebeu como dono (com quem pediu)."
  def pedidos_recebidos(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      {:ok, Repo |> Ypy.Maraca.pedidos_recebidos(scope) |> Repo.preload(:pedinte)}
    end)
  end

  @doc """
  O pedido de acesso (kernel: `Ypy.Maraca.pedir_acesso/5`) mais a notificacao
  do produto: o dono ouve no PubSub para a tela dele acender o aviso.
  """
  def pedir_acesso(%Ypy.Scope{} = scope, tipo, rkey, motivo) do
    with {:ok, %{pedido: pedido, dono_pid: dono_pid}} <-
           Repo.with_scope(scope, fn -> pedir_acesso_na_tekoa(scope, tipo, rkey, motivo) end) do
      notify(dono_pid, {:access_requested, pedido})
      {:ok, pedido}
    end
  end

  defp negar_na_tekoa(%Ypy.Scope{} = scope, %Pedido{} = pedido) do
    with {:ok, pedido} <- Ypy.Maraca.negar(Repo, scope, pedido) do
      {:ok, %{pedido: pedido, pedinte_pid: ava_public_id(scope.tekoa.id, pedido.pedinte_id)}}
    end
  end

  defp pedir_acesso_na_tekoa(%Ypy.Scope{} = scope, tipo, rkey, motivo) do
    with {:ok, pedido} <- Ypy.Maraca.pedir_acesso(Repo, scope, tipo, rkey, motivo) do
      {:ok, %{pedido: pedido, dono_pid: ava_public_id(scope.tekoa.id, pedido.dono_id)}}
    end
  end

  defp record_ids(records), do: records |> Enum.map(& &1.id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

  defp request_resource_refs(_scope, []), do: []

  defp request_resource_refs(scope, ids) do
    Repo.all(
      from(p in Pedido,
        where:
          p.tekoa_id == ^scope.tekoa.id and p.id in ^ids and
            (p.pedinte_id == ^scope.ava.id or p.dono_id == ^scope.ava.id),
        select: {p.tipo, p.recurso}
      )
    )
  end

  defp resource_names(resources, scope) do
    resources = Enum.uniq(resources)
    file_rkeys = resource_rkeys(resources, "ypy.file.v0")
    folder_rkeys = resource_rkeys(resources, "ypy.folder.v0")

    file_names = file_names(scope, file_rkeys)
    folder_names = folder_names(scope, folder_rkeys)
    file_names ++ folder_names
  end

  defp resource_rkeys(resources, tipo) do
    for {^tipo, rkey} <- resources, do: rkey
  end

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

  defp notify(nil, _message), do: :ok

  defp notify(ava_public_id, message) do
    Phoenix.PubSub.broadcast(Taina.PubSub, "maraca:ava:" <> ava_public_id, message)
  end

  @doc "Revoga a concessao ativa no kernel."
  def revogar(%Ypy.Scope{} = scope, %Concessao{} = concessao) do
    Repo.with_scope(scope, fn ->
      # Rele antes de revogar: o estado pode ter mudado desde o struct em
      # maos (revogada em outra janela), e o guard do kernel julga o atual.
      case KernelStore.get_concessao(Repo, scope.tekoa.id, concessao.id) do
        nil -> {:error, :not_found}
        %Concessao{} = atual -> Ypy.Maraca.revogar(Repo, Keys.new(), scope, atual)
      end
    end)
  end
end
