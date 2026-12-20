defmodule TainaWeb.MembersLive do
  @moduledoc """
  Moradores da comunidade (spec 6.4, boards "Moradores" do Penpot): `morador`
  cc1037dc-e8ab-80cc-8008-d5e1bc7a5a02, `zelador`
  cc1037dc-e8ab-80cc-8008-d5e1c8a5c025, `busca vazia`
  cc1037dc-e8ab-80cc-8008-d5e1cd378b7e e `acoes da pessoa`
  cc1037dc-e8ab-80cc-8008-d5e1d5f3b551.

  Lista com busca local (a lista inteira já está na memória, 50 pessoas é o
  teto do produto) e, para quem cuida (zelador), a ação "Convidar" no
  cabeçalho, a gestão dos convites coletivos e o menu de ações da pessoa. O
  papel de cada um aparece na meta da linha ("Zelador(a), entrou em 2024",
  board). Convites pendentes e convites coletivos continuam em seções
  próprias, fora da contagem de quem já entrou.

  O zelador pode promover um morador ativo a zelador, com confirmação. Não há
  rebaixamento de papel nem desativação de conta por aqui (o board troca esses
  atos por assembleia, que chega depois do MVP): o menu da pessoa oferta o que
  a caixa faz hoje, gerar o link de redefinição de senha e promover a
  zelador.
  """

  use TainaWeb, :live_view

  alias Taina.Maraca
  alias Taina.Maraca.Convite
  alias TainaWeb.InternalPath
  alias TainaWeb.Layouts
  alias TainaWeb.Time
  alias Ypy.Maraca.Ava

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:confirm_promote, nil)
     |> assign(:confirm_revoke, nil)
     |> assign(:confirm_revoke_group, nil)
     |> assign(:page_title, gettext("Moradores"))
     |> assign(:query, "")
     |> assign(:reset_link, nil)
     |> assign(:reset_member, nil)
     |> assign_members()}
  end

  @impl true
  def handle_params(_params, uri, socket) do
    {:noreply, assign(socket, :return_to, InternalPath.from_uri(uri))}
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket) do
    {:noreply, assign(socket, :query, query)}
  end

  def handle_event("retry_load", _params, socket), do: {:noreply, assign_members(socket)}

  def handle_event("reset_link", %{"id" => public_id}, socket) do
    scope = socket.assigns.current_scope
    member = Enum.find(socket.assigns.members, &(&1.public_id == public_id))

    with %Ava{} <- member,
         {:ok, %{token: token}} <- Maraca.mint_reset_link(scope, member) do
      {:noreply,
       socket
       |> assign(:reset_link, url(~p"/redefinir/#{token}"))
       |> assign(:reset_member, display_name(member))}
    else
      _ -> {:noreply, flash_error(socket, gettext("Não foi possível gerar o link. Tente de novo."))}
    end
  end

  def handle_event("close_reset", _params, socket) do
    {:noreply, socket |> assign(:reset_link, nil) |> assign(:reset_member, nil)}
  end

  def handle_event("copied", _params, socket) do
    {:noreply, Phoenix.LiveView.put_flash(socket, :info, gettext("Link copiado!"))}
  end

  # A guarda de clipboard fica no hook (JS); quando ele não consegue copiar
  # (origem insegura, sem permissão), a saída é a mão: selecionar o link e
  # copiar por conta própria.
  # Clipboard reports this event name from the JavaScript hook.
  def handle_event("copy_failed", _params, socket) do
    {:noreply,
     Phoenix.LiveView.put_flash(
       socket,
       :error,
       gettext("Não deu para copiar agora. Selecione o link e copie com a mão.")
     )}
  end

  # Convite pendente se revoga apagando a linha (não tem identidade nem dados).
  def handle_event("ask_revoke", %{"id" => public_id}, socket) do
    invite = Enum.find(socket.assigns.pendings, &(&1.public_id == public_id))
    {:noreply, assign(socket, :confirm_revoke, invite)}
  end

  def handle_event("close_confirm", _params, socket) do
    {:noreply, assign(socket, :confirm_revoke, nil)}
  end

  def handle_event("revoke", %{"id" => public_id}, socket) do
    socket = assign(socket, :confirm_revoke, nil)

    case Maraca.revoke_invite(socket.assigns.current_scope, public_id) do
      {:ok, _ava} ->
        {:noreply, socket |> assign_members() |> flash_info(gettext("Convite revogado."))}

      {:error, _reason} ->
        {:noreply, flash_error(socket, gettext("Não foi possível revogar o convite. Tente de novo."))}
    end
  end

  def handle_event("ask_revoke_group", %{"id" => public_id}, socket) do
    {:noreply, assign(socket, :confirm_revoke_group, find_group_invite(socket, public_id))}
  end

  def handle_event("close_revoke_group", _params, socket) do
    {:noreply, assign(socket, :confirm_revoke_group, nil)}
  end

  def handle_event("revoke_group", %{"id" => public_id}, socket) do
    socket = assign(socket, :confirm_revoke_group, nil)

    case Maraca.revoke_group_invite(socket.assigns.current_scope, public_id) do
      {:ok, _convite} ->
        {:noreply, socket |> assign_members() |> flash_info(gettext("Convite coletivo revogado."))}

      {:error, _reason} ->
        {:noreply, flash_error(socket, gettext("Não foi possível revogar o convite. Tente de novo."))}
    end
  end

  def handle_event("ask_promote", %{"id" => public_id}, socket) do
    {:noreply, assign(socket, :confirm_promote, find_promotable_member(socket, public_id))}
  end

  def handle_event("close_promote", _params, socket) do
    {:noreply, assign(socket, :confirm_promote, nil)}
  end

  def handle_event("promote_member", %{"id" => public_id}, socket) do
    socket = assign(socket, :confirm_promote, nil)
    {:noreply, promote_zelador(socket, public_id)}
  end

  defp active_member?(member), do: not is_nil(member.activated_at) and is_nil(member.deactivated_at)

  defp assign_members(socket) do
    scope = socket.assigns.current_scope

    with {:ok, all} <- Maraca.list_members(scope),
         {:ok, group_invites} <- load_group_invites(scope) do
      # Convite pendente não é morador: a lista separa quem já entrou de quem
      # só foi convidado, cada um com as ações certas.
      {pendings, members} = Enum.split_with(all, &invite_pending?/1)
      members = Enum.filter(members, &active_member?/1)

      socket
      |> assign(:group_invites, group_invites)
      |> assign(:load_error, false)
      |> assign(:members, members)
      |> assign(:pendings, pendings)
    else
      _reason ->
        socket
        |> assign(:group_invites, [])
        |> assign(:load_error, true)
        |> assign(:members, [])
        |> assign(:pendings, [])
    end
  end

  defp load_group_invites(scope) do
    if Maraca.zelador?(scope.ava),
      do: Maraca.list_group_invites(scope),
      else: {:ok, []}
  end

  # Zelador agindo sobre outra conta (nunca a própria) e ativa: o link de
  # redefinição é para quem NAO consegue entrar, a pessoa troca a senha
  # sozinha em Conta ("Trocar senha").
  defp can_reset?(member, scope) do
    Maraca.zelador?(scope.ava) and member.id != scope.ava.id and not is_nil(member.activated_at)
  end

  defp can_promote?(member, scope) do
    Maraca.zelador?(scope.ava) and member.id != scope.ava.id and active_member?(member) and
      Maraca.morador?(member)
  end

  defp deactivated?(member), do: not is_nil(member.deactivated_at)

  defp display_name(member) do
    member.display_name || member.username || gettext("Convite pendente")
  end

  defp find_group_invite(socket, public_id) do
    scope = socket.assigns.current_scope

    if Maraca.zelador?(scope.ava),
      do: Enum.find(socket.assigns.group_invites, &(&1.public_id == public_id))
  end

  defp find_promotable_member(socket, public_id) do
    scope = socket.assigns.current_scope

    Enum.find(
      socket.assigns.members,
      &(can_promote?(&1, scope) and &1.public_id == public_id)
    )
  end

  defp flash_error(socket, message), do: Phoenix.LiveView.put_flash(socket, :error, message)
  defp flash_info(socket, message), do: Phoenix.LiveView.put_flash(socket, :info, message)

  defp format_day_month(datetime), do: datetime |> Time.local_date() |> Calendar.strftime("%d/%m")

  defp filter_group_invites(convites, query) do
    needle = normalize(query)

    Enum.filter(convites, fn convite ->
      String.contains?(normalize(group_invite_title(convite)), needle)
    end)
  end

  defp group_invite_badge_kind(convite) do
    if Convite.active?(convite), do: "morador", else: "inactive"
  end

  defp group_invite_meta(convite) do
    cond do
      Convite.exhausted?(convite) ->
        gettext("%{used} de %{max} entraram, esgotado",
          used: convite.uses_count,
          max: convite.max_uses
        )

      Convite.expired?(convite) ->
        gettext("%{used} de %{max} entraram, expirado",
          used: convite.uses_count,
          max: convite.max_uses
        )

      true ->
        gettext("%{used} de %{max} entraram, vale até %{date}",
          used: convite.uses_count,
          max: convite.max_uses,
          date: format_day_month(convite.expires_at)
        )
    end
  end

  defp group_invite_title(%Convite{label: nil}), do: gettext("Convite coletivo")
  defp group_invite_title(%Convite{label: label}), do: label

  defp invite_path(return_to), do: ~p"/moradores/convidar?#{[return_to: return_to]}"

  defp invite_pending?(member), do: is_nil(member.activated_at)

  # Busca sem sotaque: normaliza acentos (NFD + remove marcas) e procura no nome
  # de exibição e no nome de usuário, então "joao" acha "João" e vice-versa.
  defp maybe_filtered(members, ""), do: members

  defp maybe_filtered(members, query) do
    needle = normalize(query)

    Enum.filter(members, fn member ->
      String.contains?(normalize(display_name(member)), needle) or
        String.contains?(normalize(member.username || ""), needle)
    end)
  end

  # Convite ainda não aceito: a linha existe, a pessoa ainda não entrou.
  # "Zeladora, entrou em 2024" (board): papel e ano de entrada. O ano é o da
  # comunidade (o banco grava em UTC; o ano de quem lê não é o do banco).
  defp member_meta(member) do
    if deactivated?(member) do
      gettext("Conta desativada")
    else
      gettext("%{role}, entrou em %{year}",
        role: role_label(member.papel),
        year: Time.local_date(member.inserted_at).year
      )
    end
  end

  # O trilho da direita: quem não tem menu (morador comum, conta própria)
  # fica com o chevron do board; quem tem ações leva o kebab delas.
  defp member_trailing(member, scope) do
    if can_reset?(member, scope), do: "action", else: "none"
  end

  defp normalize(value) do
    value
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{M}/u, "")
    |> String.downcase()
  end

  defp pending_meta(invite) do
    if Maraca.invite_expired?(invite),
      do: gettext("convite expirado"),
      else: gettext("aguardando a pessoa aceitar")
  end

  defp promote_zelador(socket, public_id) do
    case find_promotable_member(socket, public_id) do
      %Ava{} = member -> promote_active_member(socket, member)
      nil -> flash_error(socket, gettext("Não foi possível promover a conta. Tente de novo."))
    end
  end

  defp promote_active_member(socket, member) do
    case Maraca.update_member_role(socket.assigns.current_scope, member.public_id, :zelador) do
      {:ok, updated} ->
        socket
        |> assign_members()
        |> flash_info(gettext("%{name} agora é zelador(a).", name: display_name(updated)))

      {:error, _reason} ->
        flash_error(socket, gettext("Não foi possível promover a conta. Tente de novo."))
    end
  end

  # Convite ainda não aceito: a linha existe, a pessoa ainda não entrou.
  defp role_label(:zelador), do: gettext("Zelador(a)")
  defp role_label(:morador), do: gettext("Morador(a)")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.page flash={@flash} title={@page_title} back={~p"/"}>
      <:action :if={Maraca.zelador?(@current_scope.ava)}>
        <.button kind="secondary" size="sm" navigate={invite_path(@return_to)}>
          {gettext("Convidar")}
        </.button>
      </:action>

      <div class="col gap-6">
        <.error_card
          :if={@load_error}
          title={gettext("Não conseguimos carregar os moradores agora.")}
          retry_event="retry_load"
        />

        <% members = maybe_filtered(@members, @query) %>
        <% pendings = maybe_filtered(@pendings, @query) %>
        <% group_invites = filter_group_invites(@group_invites, @query) %>

        <%!-- phx-submit cobre a tecla "ir" do teclado mobile, que submete o
        form de verdade e recarregaria a página limpando a busca --%>
        <form id="member-search-form" phx-change="search" phx-submit="search" class="col">
          <.field
            kind="search"
            name="query"
            value={@query}
            placeholder={gettext("Buscar pessoa")}
            aria-label={gettext("Buscar pessoa")}
            autocomplete="off"
          />
        </form>

        <div :if={Maraca.zelador?(@current_scope.ava) and pendings != []} class="col gap-2">
          <p class="type-overline text-muted">{gettext("Convites pendentes")}</p>
          <ul class="list">
            <.list_row
              :for={invite <- pendings}
              kind="person"
              title={gettext("Convite pendente")}
              meta={pending_meta(invite)}
            >
              <:leading>
                <.avatar name={gettext("Convite pendente")} off />
              </:leading>
              <:actions>
                <.badge kind="inactive">{role_label(invite.papel)}</.badge>
                <.actions_menu
                  :if={Maraca.zelador?(@current_scope.ava)}
                  id={"invite-menu-#{invite.public_id}"}
                  label={gettext("Ações do convite")}
                  title={gettext("Convite pendente")}
                >
                  <:item icon="trash" kind="danger" click={JS.push("ask_revoke", value: %{id: invite.public_id})}>
                    {gettext("Revogar convite")}
                  </:item>
                </.actions_menu>
              </:actions>
            </.list_row>
          </ul>
        </div>

        <div :if={Maraca.zelador?(@current_scope.ava) and group_invites != []} class="col gap-2">
          <p class="type-overline text-muted">{gettext("Convites coletivos")}</p>
          <ul class="list">
            <.list_row
              :for={convite <- group_invites}
              kind="person"
              title={group_invite_title(convite)}
              meta={group_invite_meta(convite)}
            >
              <:leading>
                <.avatar name={group_invite_title(convite)} off={not Convite.active?(convite)} />
              </:leading>
              <:actions>
                <.badge kind={group_invite_badge_kind(convite)}>{role_label(:morador)}</.badge>
                <.actions_menu
                  id={"group-invite-menu-#{convite.public_id}"}
                  label={gettext("Ações do convite coletivo")}
                  title={group_invite_title(convite)}
                >
                  <:item icon="trash" kind="danger" click={JS.push("ask_revoke_group", value: %{id: convite.public_id})}>
                    {gettext("Revogar convite")}
                  </:item>
                </.actions_menu>
              </:actions>
            </.list_row>
          </ul>
        </div>

        <ul class="list">
          <.list_row
            :for={member <- members}
            kind="person"
            title={display_name(member)}
            meta={member_meta(member)}
            trailing={member_trailing(member, @current_scope)}
          >
            <:leading>
              <.avatar name={display_name(member)} off={deactivated?(member)} />
            </:leading>
            <:actions :if={can_reset?(member, @current_scope)}>
              <.actions_menu
                id={"member-menu-#{member.public_id}"}
                label={gettext("Ações da conta")}
                title={display_name(member)}
              >
                <:item
                  icon="link"
                  click={JS.push("reset_link", value: %{id: member.public_id})}
                >
                  {gettext("Gerar link de redefinição de senha")}
                </:item>
                <:item
                  :if={can_promote?(member, @current_scope)}
                  icon="shield"
                  click={JS.push("ask_promote", value: %{id: member.public_id})}
                >
                  {gettext("Promover a zelador")}
                </:item>
              </.actions_menu>
            </:actions>
          </.list_row>
        </ul>

        <.empty_state
          :if={members == [] and pendings == [] and group_invites == [] and not @load_error}
          icon="folder"
          title={gettext("Ninguém com esse nome")}
          body={gettext("Confira a escrita ou procure por outro nome.")}
          tag="h2"
        />

      </div>

      <.dialog id="reset-link-modal" show={@reset_link != nil} on_cancel={JS.push("close_reset")}>
        <h2 id="reset-link-modal-title" class="type-h3 mb-3">{gettext("Link de redefinição de senha")}</h2>
        <p class="type-body text-secondary mb-4">
          {gettext(
            "Entregue este link para %{name} pelo mesmo canal do convite. Com ele, a pessoa cria uma senha nova. O link expira em 1 hora.",
            name: @reset_member
          )}
        </p>
        <div class="row gap-3 surface-default radius-md p-4 border-subtle mb-4">
          <span class="type-mono-sm truncate flex-1">{@reset_link}</span>
          <.icon name="link" size={18} class="text-brand" />
        </div>
        <.button id="copy-reset" kind="primary" class="w-full" phx-hook="Clipboard" data-copy={@reset_link}>
          {gettext("Copiar link")}
        </.button>
      </.dialog>

      <.dialog
        id="confirm-revoke"
        show={@confirm_revoke != nil}
        kind="destructive"
        title={gettext("Revogar este convite?")}
        body={
          gettext(
            "O link deixa de funcionar na hora: quem tiver o link não consegue mais entrar com ele. A pessoa ainda não entrou, então não some nenhuma conta. Você pode gerar um convite novo quando quiser."
          )
        }
        confirm_label={gettext("Revogar convite")}
        on_confirm={JS.push("revoke", value: %{id: @confirm_revoke && @confirm_revoke.public_id})}
        on_cancel={JS.push("close_confirm")}
      />

      <.dialog
        id="confirm-revoke-group"
        show={@confirm_revoke_group != nil}
        kind="destructive"
        title={gettext("Revogar este convite coletivo?")}
        body={
          gettext(
            "O link deixa de funcionar na hora para novas entradas. Quem já entrou com este convite continua com a conta ativa."
          )
        }
        confirm_label={gettext("Revogar convite")}
        on_confirm={
          JS.push("revoke_group", value: %{id: @confirm_revoke_group && @confirm_revoke_group.public_id})
        }
        on_cancel={JS.push("close_revoke_group")}
      />

      <.dialog
        id="confirm-promote"
        show={@confirm_promote != nil}
        kind="confirm"
        title={gettext("Promover %{name} a zelador?", name: @confirm_promote && display_name(@confirm_promote))}
        body={
          gettext(
            "%{name} passa a cuidar da máquina: disco, backups e convites. Para abrir a casa de outro morador, continua precisando pedir acesso como todo mundo.",
            name: @confirm_promote && display_name(@confirm_promote)
          )
        }
        confirm_label={gettext("Promover a zelador")}
        on_confirm={
          JS.push("promote_member", value: %{id: @confirm_promote && @confirm_promote.public_id})
        }
        on_cancel={JS.push("close_promote")}
      />
    </Layouts.page>
    """
  end
end
