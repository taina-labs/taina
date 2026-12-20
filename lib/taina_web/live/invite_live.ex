defmodule TainaWeb.InviteLive do
  @moduledoc """
  Convidar moradores (spec 6.4, boards "Convidar" do Penpot): `papel`
  cc1037dc-e8ab-80cc-8008-d5e1fee9b2ca e `link`
  cc1037dc-e8ab-80cc-8008-d5e20253520b. São dois estados de uma tela: quem
  convida escolhe o papel (RadioCards com o que cada papel pode) e recebe o
  link com QR (RFC 002 D6, RFC_003 seção 4).

  São dois QR: o link https da web (o QRCard do board) e o deep link `taina://`
  do aplicativo (contrato review 0.1.0, E). QR renderizado no servidor
  (`eqrcode`, SVG inline, zero JS); copiar e compartilhar ficam nos hooks
  Clipboard e Share. O convite não pede e-mail: o token viaja no link e a
  pessoa escolhe nome e senha ao aceitar.
  """

  use TainaWeb, :live_view

  alias Taina.Maraca
  alias Taina.Maraca.Convite
  alias TainaWeb.InternalPath
  alias TainaWeb.InviteLink
  alias TainaWeb.Layouts

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope

    if Maraca.zelador?(scope.ava) do
      {:ok,
       socket
       |> assign(:app_url, nil)
       |> assign(:created_group, nil)
       |> assign(:errors, %{})
       |> assign(:invite_url, nil)
       |> assign(:label, "")
       |> assign(:max_uses, Integer.to_string(Convite.default_max_uses()))
       |> assign(:mode, "individual")
       |> assign(:page_title, gettext("Convidar moradores"))
       |> assign(:return_to, InternalPath.return_to(params["return_to"], ~p"/moradores"))
       |> assign(:role, "morador")}
    else
      {:ok,
       socket
       |> Phoenix.LiveView.put_flash(:error, gettext("Só quem cuida da comunidade pode convidar pessoas."))
       |> Phoenix.LiveView.redirect(to: ~p"/")}
    end
  end

  @impl true
  def handle_event("set_mode", %{"mode" => mode}, socket) when mode in ~W(individual group) do
    {:noreply,
     socket
     |> assign(:errors, %{})
     |> assign(:mode, mode)}
  end

  def handle_event("set_mode", _params, socket), do: {:noreply, socket}

  # O rádio nativo do RadioCard manda o form inteiro no phx-change; o estado
  # do papel vive no to_form (o card reflete o valor, igual ao HTML).
  @impl true
  def handle_event("set_role", %{"invite" => %{"role" => role}}, socket) when role in ~W(morador zelador) do
    {:noreply, assign(socket, :role, role)}
  end

  def handle_event("set_role", _params, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("validate_group", %{"group_invite" => params}, socket) do
    {:noreply, assign_group_form(socket, group_form(params))}
  end

  def handle_event("validate_group", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_event("generate_group", %{"group_invite" => params}, socket) do
    {:noreply, submit_group_invite(socket, group_form(params))}
  end

  def handle_event("generate_group", _params, socket) do
    params = %{"label" => socket.assigns.label, "max_uses" => socket.assigns.max_uses}

    {:noreply, submit_group_invite(socket, group_form(params))}
  end

  @impl true
  def handle_event("generate", _params, socket) do
    scope = socket.assigns.current_scope
    role = String.to_existing_atom(socket.assigns.role)

    case Maraca.invite_user(scope.ava, scope.tekoa, role: role) do
      {:ok, %{token: token}} ->
        invite_url = url(~p"/convite/#{token}")

        {:noreply,
         socket
         |> assign(:app_url, InviteLink.deep_link(token))
         |> assign(:created_group, nil)
         |> assign(:invite_url, invite_url)
         |> Phoenix.LiveView.put_flash(:info, gettext("Convite criado. Envie o link para a pessoa."))}

      {:error, _reason} ->
        {:noreply,
         Phoenix.LiveView.put_flash(socket, :error, gettext("Não foi possível gerar o convite. Tente de novo."))}
    end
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

  def handle_event("reset", _params, socket) do
    {:noreply,
     socket
     |> assign(:app_url, nil)
     |> assign(:created_group, nil)
     |> assign(:errors, %{})
     |> assign(:invite_url, nil)}
  end

  defp assign_group_form(socket, form) do
    socket
    |> assign(:errors, form.errors)
    |> assign(:label, form.label)
    |> assign(:max_uses, form.max_uses)
  end

  defp submit_group_invite(socket, %{errors: errors} = form) when map_size(errors) == 0 do
    scope = socket.assigns.current_scope

    case Maraca.create_group_invite(scope.ava, scope.tekoa,
           label: form.values.label,
           max_uses: form.values.max_uses
         ) do
      {:ok, %{convite: convite, token: token}} ->
        socket
        |> assign(:app_url, InviteLink.deep_link(token))
        |> assign(:created_group, %{label: convite.label, max_uses: convite.max_uses})
        |> assign(:errors, %{})
        |> assign(:invite_url, url(~p"/convite/#{token}"))
        |> assign(:label, convite.label || "")
        |> assign(:max_uses, Integer.to_string(convite.max_uses))
        |> Phoenix.LiveView.put_flash(
          :info,
          gettext("Convite coletivo criado. Compartilhe o link com o grupo.")
        )

      {:error, _reason} ->
        Phoenix.LiveView.put_flash(
          socket,
          :error,
          gettext("Não foi possível gerar o convite. Tente de novo.")
        )
    end
  end

  defp submit_group_invite(socket, form), do: assign_group_form(socket, form)

  defp group_form(params) do
    max_uses = params |> Map.get("max_uses", "") |> String.trim()
    label = Map.get(params, "label", "")

    max_uses_result = parse_max_uses(max_uses)
    label_result = parse_label(label)

    %{
      errors: group_errors(max_uses_result, label_result),
      label: label,
      max_uses: max_uses,
      values: %{
        label: ok_value(label_result),
        max_uses: ok_value(max_uses_result)
      }
    }
  end

  defp group_errors(max_uses_result, label_result) do
    Enum.reduce(
      [
        {:max_uses, max_uses_result, gettext("Escolha um número entre 2 e 30.")},
        {:label, label_result, gettext("Use no máximo 60 caracteres.")}
      ],
      %{},
      &put_group_error/2
    )
  end

  defp put_group_error({key, :error, message}, errors), do: Map.put(errors, key, [message])
  defp put_group_error({_key, {:ok, _value}, _message}, errors), do: errors

  defp ok_value({:ok, value}), do: value
  defp ok_value(:error), do: nil

  defp parse_max_uses(value) do
    with {max_uses, ""} <- Integer.parse(value),
         true <- max_uses >= Convite.min_uses() and max_uses <= Convite.max_uses() do
      {:ok, max_uses}
    else
      _other -> :error
    end
  end

  defp parse_label(label) do
    trimmed = String.trim(label)

    if String.length(trimmed) <= Convite.max_label_length() do
      {:ok, blank_to_nil(trimmed)}
    else
      :error
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(label), do: label

  defp invite_caption(nil), do: gettext("O convite vale por 7 dias.")

  defp invite_caption(%{max_uses: max_uses}) do
    gettext("Até %{max_uses} pessoas podem entrar com este link. Vale por 7 dias.",
      max_uses: max_uses
    )
  end

  defp reset_label(nil), do: gettext("Convidar outra pessoa")
  defp reset_label(_created_group), do: gettext("Criar outro convite")

  defp return_label(return_to) do
    case URI.parse(return_to).path do
      "/conta" -> back_label(gettext("Conta"))
      _ -> back_label(gettext("Moradores"))
    end
  end

  defp qr_svg(invite_url) do
    invite_url
    |> EQRCode.encode()
    |> EQRCode.svg(viewbox: true)
    # The SVG markup comes from EQRCode.svg/2, not from the encoded URL.
    # credo:disable-for-next-line OeditusCredo.Check.Security.XSSVulnerability
    |> Phoenix.HTML.raw()
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :form, to_form(%{"role" => assigns.role}, as: :invite))

    ~H"""
    <Layouts.page flash={@flash} title={@page_title} back={@return_to} back_label={return_label(@return_to)}>
      <div class="col gap-6">
        <%= if @invite_url do %>
          <%= if @created_group do %>
            <p :if={@created_group.label} class="type-label text-center">{@created_group.label}</p>
          <% end %>

          <.qr_card
            svg={qr_svg(@invite_url)}
            link={@invite_url}
            id="copy-invite"
            phx-hook="Clipboard"
            data-copy={@invite_url}
          />

          <div class="col gap-2">
            <p class="type-overline text-muted">{gettext("Pelo aplicativo")}</p>
            <div class="qr-card" role="img" aria-label={gettext("QR code do convite para o aplicativo")}>
              {qr_svg(@app_url)}
            </div>
            <p class="type-body-sm text-secondary text-center">
              {gettext("No aplicativo, escaneie este QR ou cole o link no campo de convite.")}
            </p>
          </div>

          <.button
            id="share-invite"
            kind="secondary"
            class="w-full"
            phx-hook="Share"
            data-url={@invite_url}
            data-title={gettext("Convite para a caixa da comunidade")}
          >
            {gettext("Compartilhar convite")}
          </.button>
          <button type="button" class="type-label text-brand text-center" phx-click="reset">
            {reset_label(@created_group)}
          </button>
          <p class="type-caption text-muted text-center">
            {invite_caption(@created_group)}
          </p>
        <% else %>
          <div class="segmented" role="group" aria-label={gettext("Tipo de convite")}>
            <button
              type="button"
              id="invite-mode-individual"
              phx-click="set_mode"
              phx-value-mode="individual"
              aria-pressed={to_string(@mode == "individual")}
              class={["segmented__item", @mode == "individual" && "segmented__item--selected"]}
            >
              {gettext("Uma pessoa")}
            </button>
            <button
              type="button"
              id="invite-mode-group"
              phx-click="set_mode"
              phx-value-mode="group"
              aria-pressed={to_string(@mode == "group")}
              class={["segmented__item", @mode == "group" && "segmented__item--selected"]}
            >
              {gettext("Grupo")}
            </button>
          </div>

          <%= if @mode == "group" do %>
            <form id="group-invite-form" phx-change="validate_group" phx-submit="generate_group" class="col gap-5">
              <p class="type-body-sm text-secondary">
                {gettext("Todo mundo entra como morador. Se precisar, dá para promover alguém a zelador depois em Moradores.")}
              </p>

              <.field
                id="group_invite_max_uses"
                name="group_invite[max_uses]"
                label={gettext("Quantas pessoas podem entrar")}
                value={@max_uses}
                errors={Map.get(@errors, :max_uses, [])}
                inputmode="numeric"
                help={gettext("Entre 2 e 30 pessoas.")}
                required
              />

              <.field
                id="group_invite_label"
                name="group_invite[label]"
                label={gettext("Identificação do convite (opcional)")}
                value={@label}
                errors={Map.get(@errors, :label, [])}
                placeholder={gettext("ex.: Grupo da família")}
                maxlength={Convite.max_label_length()}
                help={gettext("Só aparece para quem cuida da comunidade.")}
              />

              <.button type="submit" kind="primary" class="w-full" phx-disable-with={gettext("Gerando...")}>
                {gettext("Criar convite coletivo")}
              </.button>
              <p class="type-caption text-muted">
                {gettext("O link vale por 7 dias ou até atingir o limite. Dá para revogar depois.")}
              </p>
            </form>
          <% else %>
            <form id="invite-form" phx-change="set_role" phx-submit="generate" class="col gap-5">
              <div class="col gap-3">
                <p class="type-overline text-muted">{gettext("PAPEL NO CONVITE")}</p>
                <.radio_card
                  field={@form[:role]}
                  value="morador"
                  label={gettext("Morador")}
                  description={gettext("Vê a praça e ganha uma casa própria.")}
                />
                <.radio_card
                  field={@form[:role]}
                  value="zelador"
                  label={gettext("Zelador")}
                  description={gettext("Cuida da máquina: disco, backups e convites. Para abrir uma casa, pede como todo mundo.")}
                />
              </div>

              <.button type="submit" kind="primary" class="w-full" phx-disable-with={gettext("Gerando...")}>
                {gettext("Criar convite")}
              </.button>
              <p class="type-caption text-muted">
                {gettext("Você cria convites só quando quiser. Dá para cancelar depois.")}
              </p>
            </form>
          <% end %>
        <% end %>
      </div>
    </Layouts.page>
    """
  end
end
