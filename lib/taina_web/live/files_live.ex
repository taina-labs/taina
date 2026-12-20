defmodule TainaWeb.FilesLive do
  @moduledoc """
  Navegador de Documentos (Ybira): pastas e arquivos da zona corrente. A zona
  é a aba: `/documentos` é a casa e `/documentos/praca` é a praça. Dentro de uma
  pasta, cada item legível aparece sem herdar a zona da pasta. Não há seletor
  de zona na tela e não há badge de zona por linha (a aba inteira já é a zona). Boards
  "Servico / Ybira Praca / padrao" cc1037dc-e8ab-80cc-8008-d5e07c15fbae,
  "pasta" ...d5e1868d4043, "vazio" ...d5e189a70758, "Servico / Ybira Casa /
  padrao" ...d5e18bcb3a18 e "vazio" ...d5e18f3ae917 (mais os quadros "Web 768"
  e "Web", docs/web-revamp-spec.md 6.2).

  As ações de linha moram no `actions_menu` (sheet no mobile, popover no
  desktop): Abrir, Baixar, Publicar na praça / Voltar para a casa, Mover,
  Renomear, Remover. Quais aparecem é função pura do (item, escopo); Remover
  abre o diálogo destrutivo. Pastas aceitam arquivos arrastados
  (`data-drop-folder`, hook DnD) e soltar arquivos do sistema navega ao envio.

  Saíram do navegador antigo o que os boards não mostram: alternância
  lista/grade, o seletor Praça/Casa e o mini-modal de espaço (o espaço mora
  no cartão do hub e em /armazenamento). A ordenação (recentes, nome,
  tamanho) aparece em pílulas quando há mais de um item.
  """

  use TainaWeb, :live_view

  import TainaWeb.Files.ViewModel

  alias Taina.Maraca
  alias Taina.Ybira
  alias TainaWeb.InternalPath
  alias TainaWeb.Layouts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Documentos"))
     |> assign(:selection, MapSet.new())
     |> assign(:selection_zones, %{})}
  end

  @impl true
  def handle_params(params, uri, socket) do
    scope = socket.assigns.current_scope
    folder_rkey = params["folder_id"]
    return_to = InternalPath.from_uri(uri)
    {sort_key, sort} = parse_sort(params["ordem"])

    case load_folder(scope, folder_rkey) do
      {:ok, folder} ->
        zona = zone_of(socket.assigns.live_action, folder)

        case load_page(scope, folder_rkey, zona, sort) do
          {:ok, page} ->
            {:noreply, assign_page(socket, folder, zona, folder_rkey, page, return_to, sort_key, sort)}

          {:error, _reason} ->
            {:noreply,
             socket
             |> put_flash(:error, gettext("Não foi possível carregar a pasta."))
             |> push_navigate(to: ~p"/documentos")}
        end

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("Pasta não encontrada."))
         |> push_navigate(to: ~p"/documentos")}

      # Casa de outra pessoa: a pasta em si não é para os nossos olhos, volta
      # ao início com o porquê.
      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           gettext("Esta pasta é particular. Só quem a guardou, e quem essa pessoa deixar, vê.")
         )
         |> push_navigate(to: ~p"/documentos")}
    end
  end

  defp apply_selected_items(selection, operation) do
    selection
    |> sort_selection()
    |> Enum.reduce({0, 0}, fn {kind, id}, {succeeded, failed} ->
      case operation.(kind, id) do
        {:ok, _item} -> {succeeded + 1, failed}
        {:error, _reason} -> {succeeded, failed + 1}
      end
    end)
  end

  defp apply_zona(scope, "file", "publicar", id), do: Ybira.publicar_file(scope, id)
  # --- casca imperativa: o handle_params só assign/stream ---
  defp apply_zona(scope, "file", "voltar", id), do: Ybira.tirar_file_da_praca(scope, id)
  defp apply_zona(scope, "folder", "publicar", id), do: Ybira.publicar_folder(scope, id)
  defp apply_zona(scope, "folder", "voltar", id), do: Ybira.tirar_folder_da_praca(scope, id)

  defp assign_page(socket, folder, zona, folder_rkey, page, return_to, sort_key, sort) do
    breadcrumb =
      case folder do
        nil ->
          []

        %{rkey: rkey} ->
          # A cadeia vem de `Ybira.folder_path/2` (raiz -> atual, inclusive).
          # Se ela falhou por baixo (pasta apagada no meio da requisição, por
          # exemplo), cai para o elo único de hoje em vez de quebrar a tela.
          case Ybira.folder_path(socket.assigns.current_scope, rkey) do
            {:ok, path} -> path
            {:error, _reason} -> [%{rkey: rkey, nome: folder.nome}]
          end
      end

    socket
    |> assign(:breadcrumb, breadcrumb)
    |> assign(:confirm, nil)
    |> assign(:crumbs, crumbs(zona, breadcrumb))
    |> assign(:file_count, length(page.files))
    |> assign(:folder, folder)
    |> assign(:folder_counts, folder_counts(socket.assigns.current_scope, page.folders))
    |> assign(:folder_rkey, folder_rkey)
    |> assign(:folders, page.folders)
    |> assign(:has_selectable?, any_selectable?(socket.assigns.current_scope, page.folders, page.files))
    |> assign(:item_count, length(page.folders) + length(page.files))
    |> assign(:modal, nil)
    |> assign(:move_target, nil)
    |> assign(:move_tree, [])
    |> assign(:names, page.names)
    |> assign(:next_cursor, page.next_cursor)
    |> assign(:page_title, page_title(folder))
    |> assign(:rename_target, nil)
    |> assign(:return_to, return_to)
    |> assign(:selection, MapSet.new())
    |> assign(:selection_zones, %{})
    |> assign(:sort, sort)
    |> assign(:sort_key, sort_key)
    |> assign(:zona, zona)
    |> stream(:files, page.files, reset: true)
  end

  defp delete_selected_items(scope, selection) do
    apply_selected_items(selection, fn
      "file", id -> Ybira.delete_file(scope, id)
      "folder", id -> Ybira.delete_folder(scope, id)
    end)
  end

  defp publish_selected_items(scope, selection) do
    apply_selected_items(selection, fn
      "file", id -> Ybira.publicar_file(scope, id)
      "folder", id -> Ybira.publicar_folder(scope, id)
    end)
  end

  defp unpublish_selected_items(scope, selection) do
    apply_selected_items(selection, fn
      "file", id -> Ybira.tirar_file_da_praca(scope, id)
      "folder", id -> Ybira.tirar_folder_da_praca(scope, id)
    end)
  end

  defp any_selectable?(scope, folders, files) do
    Enum.any?(folders, &own?(scope, &1)) or Enum.any?(files, &own?(scope, &1))
  end

  # "Pasta, 4 itens" (board): o agregado por pasta vem do contexto e vira o
  # meta da linha. Falha do agregado não derruba a listagem: a linha fica só
  # com "Pasta".
  defp folder_counts(scope, folders) do
    case Ybira.folder_item_counts(scope, Enum.map(folders, & &1.id)) do
      {:ok, counts} -> counts
      {:error, _reason} -> %{}
    end
  end

  defp load_folder(_scope, nil), do: {:ok, nil}
  defp load_folder(scope, rkey), do: Ybira.get_folder(scope, rkey)

  # Na raiz, a zona filtra no banco antes da paginação. Dentro de uma pasta,
  # cada item legível aparece sem herdar a zona da pasta.
  defp load_page(scope, folder_rkey, zona, sort) do
    with {:ok, %{folders: folders, files: files, next_cursor: next_cursor}} <-
           Ybira.list_folder_contents(scope, folder_rkey, zona: zona, sort: sort),
         {:ok, members} <- Maraca.list_members(scope) do
      {:ok,
       %{
         folders: folders,
         files: files,
         next_cursor: next_cursor,
         names: name_map(members)
       }}
    end
  end

  defp maybe_selection_flash(socket, action, succeeded, failed) do
    case selection_flash(action, succeeded, failed) do
      nil -> socket
      {kind, message} -> put_flash(socket, kind, message)
    end
  end

  defp move_selected_items(scope, selection, target) do
    apply_selected_items(selection, fn
      "file", id -> Ybira.move_file(scope, id, target)
      "folder", id -> Ybira.move_folder(scope, id, target)
    end)
  end

  defp move_error_message(:circular_reference), do: gettext("Não dá para mover uma pasta para dentro dela mesma.")

  defp move_error_message(reason) when reason in [:forbidden, :not_owner],
    do: gettext("Só quem guardou este item pode mover.")

  defp move_error_message(:not_found), do: gettext("Só dá para mover para as suas pastas.")
  defp move_error_message(_other), do: gettext("Não foi possível mover agora.")

  defp rename_error_message(reason) when reason in [:forbidden, :not_owner],
    do: gettext("Só quem guardou este item pode renomear.")

  defp rename_error_message(:not_found), do: gettext("Este item não existe mais.")
  defp rename_error_message(%Ecto.Changeset{}), do: gettext("Escolha um nome válido.")
  defp rename_error_message(_other), do: gettext("Não foi possível renomear.")

  defp owned_resource(scope, "file", rkey) do
    case Ybira.get_file(scope, rkey) do
      {:ok, file} -> if own?(scope, file), do: {:ok, file}, else: {:error, :not_owner}
      {:error, reason} -> {:error, reason}
    end
  end

  defp owned_resource(scope, "folder", rkey) do
    case Ybira.get_folder(scope, rkey) do
      {:ok, folder} -> if own?(scope, folder), do: {:ok, folder}, else: {:error, :not_owner}
      {:error, reason} -> {:error, reason}
    end
  end

  # Recarrega a pasta atual reaproveitando o handle_params.
  defp refresh(socket) do
    to = listing_path(socket.assigns.folder_rkey, socket.assigns.zona, socket.assigns.sort_key)

    push_patch(socket, to: to)
  end

  defp selected_items(scope, selection) do
    selection
    |> sort_selection()
    |> Enum.flat_map(fn {kind, id} ->
      case owned_resource(scope, kind, id) do
        {:ok, item} -> [%{kind: kind, id: id, item: item}]
        {:error, _reason} -> []
      end
    end)
  end

  defp update_zone(socket, kind, action, id) do
    scope = socket.assigns.current_scope

    case apply_zona(scope, kind, action, id) do
      {:ok, _} ->
        socket |> put_flash(:info, zona_flash(action, :ok)) |> refresh()

      {:error, _reason} ->
        socket |> put_flash(:error, zona_flash(action, :error)) |> refresh()
    end
  end

  @impl true
  def handle_event("load_more", _params, socket) do
    %{next_cursor: offset, folder_rkey: folder_rkey, sort: sort, zona: zona} = socket.assigns

    if offset do
      case Ybira.list_folder_contents(socket.assigns.current_scope, folder_rkey,
             zona: zona,
             offset: offset,
             sort: sort
           ) do
        {:ok, %{files: files, next_cursor: next_cursor}} ->
          {:noreply,
           socket
           |> assign(:file_count, socket.assigns.file_count + length(files))
           |> assign(
             :has_selectable?,
             socket.assigns.has_selectable? or Enum.any?(files, &own?(socket.assigns.current_scope, &1))
           )
           |> assign(:item_count, socket.assigns.item_count + length(files))
           |> assign(:next_cursor, next_cursor)
           |> stream(:files, files)}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, gettext("Não foi possível carregar mais itens."))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle_selection", %{"kind" => kind, "id" => id}, socket) when kind in ["file", "folder"] do
    case owned_resource(socket.assigns.current_scope, kind, id) do
      {:ok, item} ->
        selection = toggle_selection(socket.assigns.selection, {kind, id})
        selection_zones = toggle_selection_zona(socket.assigns.selection_zones, {kind, id}, item.zona)
        {:noreply, socket |> assign(:selection, selection) |> assign(:selection_zones, selection_zones)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Só dá para selecionar itens seus."))}
    end
  end

  def handle_event("clear_selection", _params, socket) do
    {:noreply, socket |> assign(:selection, MapSet.new()) |> assign(:selection_zones, %{})}
  end

  def handle_event("ask_delete_selected", _params, socket) do
    count = MapSet.size(socket.assigns.selection)

    if count == 0 do
      {:noreply, socket}
    else
      {:noreply, assign(socket, :confirm, %{kind: "selection-delete", count: count})}
    end
  end

  def handle_event("ask_publish_selected", _params, socket) do
    casa_items =
      selection_items_for_zona(
        socket.assigns.selection,
        socket.assigns.selection_zones,
        :casa
      )

    count = MapSet.size(casa_items)

    if count == 0 do
      {:noreply, socket}
    else
      {:noreply,
       assign(socket, :confirm, %{
         kind: "selection-publish",
         count: count,
         has_folder?: selection_has_folder?(casa_items)
       })}
    end
  end

  def handle_event("confirm_publish_selected", _params, socket) do
    casa_items =
      selection_items_for_zona(
        socket.assigns.selection,
        socket.assigns.selection_zones,
        :casa
      )

    {published, failed} = publish_selected_items(socket.assigns.current_scope, casa_items)

    socket =
      socket
      |> assign(:confirm, nil)
      |> assign(:selection, MapSet.new())
      |> assign(:selection_zones, %{})
      |> maybe_selection_flash(:publish, published, failed)

    {:noreply, refresh(socket)}
  end

  def handle_event("unpublish_selected", _params, socket) do
    praca_items =
      selection_items_for_zona(
        socket.assigns.selection,
        socket.assigns.selection_zones,
        :praca
      )

    if MapSet.size(praca_items) == 0 do
      {:noreply, socket}
    else
      {unpublished, failed} = unpublish_selected_items(socket.assigns.current_scope, praca_items)

      socket =
        socket
        |> assign(:selection, MapSet.new())
        |> assign(:selection_zones, %{})
        |> maybe_selection_flash(:unpublish, unpublished, failed)

      {:noreply, refresh(socket)}
    end
  end

  def handle_event("open_move_selected", _params, socket) do
    case selected_items(socket.assigns.current_scope, socket.assigns.selection) do
      [] ->
        {:noreply, socket}

      items ->
        case Ybira.list_folders(socket.assigns.current_scope) do
          {:ok, folders} ->
            owned_folders = Enum.filter(folders, &own?(socket.assigns.current_scope, &1))
            excluded_ids = folder_exclusions(owned_folders, selected_folder_ids(items))

            {:noreply,
             socket
             |> assign(:modal, "move")
             |> assign(:move_target, %{kind: "selection", id: nil, name: selection_name(length(items))})
             |> assign(:move_tree, folder_tree(owned_folders, excluded_ids))}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, gettext("Não foi possível abrir as pastas."))}
        end
    end
  end

  def handle_event("move_selected", %{"target" => target}, socket) do
    target = normalize_target(target)
    {moved, failed} = move_selected_items(socket.assigns.current_scope, socket.assigns.selection, target)

    socket =
      socket
      |> assign(:modal, nil)
      |> assign(:move_target, nil)
      |> assign(:selection, MapSet.new())
      |> assign(:selection_zones, %{})
      |> maybe_selection_flash(:move, moved, failed)

    {:noreply, refresh(socket)}
  end

  def handle_event("confirm_delete_selected", _params, socket) do
    {deleted, failed} = delete_selected_items(socket.assigns.current_scope, socket.assigns.selection)

    socket =
      socket
      |> assign(:confirm, nil)
      |> assign(:selection, MapSet.new())
      |> assign(:selection_zones, %{})
      |> maybe_selection_flash(:delete, deleted, failed)

    {:noreply, refresh(socket)}
  end

  def handle_event("open_modal", %{"modal" => modal}, socket) do
    {:noreply, assign(socket, :modal, modal)}
  end

  def handle_event("open_rename", %{"kind" => kind, "id" => id, "name" => name}, socket) do
    {:noreply, socket |> assign(:modal, "rename") |> assign(:rename_target, %{kind: kind, id: id, name: name})}
  end

  def handle_event("open_move", %{"kind" => kind, "id" => id, "name" => name}, socket) do
    # O seletor só oferece pastas SUAS: mover para pasta alheia o servidor
    # recusa, então a UI não pode oferecer.
    case Ybira.list_folders(socket.assigns.current_scope) do
      {:ok, folders} ->
        owned_folders = Enum.filter(folders, &own?(socket.assigns.current_scope, &1))

        excluded_ids = excluded_move_folder_ids(kind, id, owned_folders)

        {:noreply,
         socket
         |> assign(:modal, "move")
         |> assign(:move_target, %{kind: kind, id: id, name: name})
         |> assign(:move_tree, folder_tree(owned_folders, excluded_ids))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Não foi possível abrir as pastas."))}
    end
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:confirm, nil)
     |> assign(:modal, nil)
     |> assign(:move_target, nil)
     |> assign(:move_tree, [])
     |> assign(:rename_target, nil)}
  end

  # Soltar arquivos do sistema sobre a página: o destino é o upload da pasta
  # atual. O guard de preventDefault mora no hook DnD (JS); sem ele, o
  # navegador navega para fora do app quando o arrasto vem do sistema.
  def handle_event("drop_files", _params, socket) do
    {:noreply, push_navigate(socket, to: upload_path(socket.assigns.folder_rkey, socket.assigns.return_to))}
  end

  def handle_event("create_folder", %{"folder" => %{"name" => name}}, socket) do
    # A pasta nasce sempre na casa: o kernel não aceita zona na criação
    # (Ybira.create_folder só fala nome e pai). A praça é um passo seguinte,
    # no menu do item; a cópia do modal promete só o que o sistema faz.
    case Ybira.create_folder(socket.assigns.current_scope, %{
           name: name,
           parent_rkey: socket.assigns.folder_rkey
         }) do
      {:ok, _folder} ->
        {:noreply, socket |> put_flash(:info, gettext("Pasta criada.")) |> refresh()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, gettext("Não foi possível criar a pasta."))}
    end
  end

  def handle_event("rename_item", %{"folder" => %{"name" => name}}, socket) do
    case socket.assigns.rename_target do
      nil ->
        {:noreply, socket}

      %{kind: kind, id: id} ->
        result =
          case kind do
            "folder" -> Ybira.rename_folder(socket.assigns.current_scope, id, name)
            "file" -> Ybira.rename_file(socket.assigns.current_scope, id, name)
            _ -> {:error, :invalid_kind}
          end

        case result do
          {:ok, _} -> {:noreply, refresh(socket)}
          {:error, reason} -> {:noreply, put_flash(socket, :error, rename_error_message(reason))}
        end
    end
  end

  # Mover por seletor (botões do modal) ou por arrastar-e-soltar (hook DnD): os
  # dois caem aqui. `target` vazio = raiz.
  # This event name is the contract with the JavaScript DnD hook in assets/js/hooks.js.
  def handle_event("move_item", %{"kind" => kind, "id" => id} = params, socket) do
    target = normalize_target(params["target"])

    result =
      case kind do
        "file" -> Ybira.move_file(socket.assigns.current_scope, id, target)
        "folder" -> Ybira.move_folder(socket.assigns.current_scope, id, target)
        _ -> {:error, :invalid_kind}
      end

    case result do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Movido.")) |> refresh()}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:modal, nil)
         |> put_flash(:error, move_error_message(reason))}
    end
  end

  def handle_event("ask_delete", %{"kind" => kind, "id" => id, "name" => name}, socket) do
    {:noreply, assign(socket, :confirm, %{kind: kind, id: id, name: name})}
  end

  def handle_event("confirm_delete", _params, %{assigns: %{confirm: %{kind: "folder", id: id}}} = socket) do
    case Ybira.delete_folder(socket.assigns.current_scope, id) do
      {:ok, :deleted} ->
        {:noreply,
         socket
         |> assign(:confirm, nil)
         |> put_flash(:info, gettext("Pasta movida para a lixeira."))
         |> refresh()}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:confirm, nil)
         |> put_flash(:error, gettext("Não foi possível remover a pasta."))}
    end
  end

  def handle_event("confirm_delete", _params, %{assigns: %{confirm: %{kind: "file", id: id}}} = socket) do
    case Ybira.delete_file(socket.assigns.current_scope, id) do
      {:ok, _file} ->
        {:noreply,
         socket
         |> assign(:confirm, nil)
         |> put_flash(:info, gettext("Arquivo movido para a lixeira."))
         |> refresh()}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign(:confirm, nil)
         |> put_flash(:error, gettext("Não foi possível remover o arquivo."))}
    end
  end

  def handle_event("confirm_delete", _params, socket) do
    {:noreply, assign(socket, :confirm, nil)}
  end

  # Publicar arquivo e voltar para casa são ações diretas. Publicar pasta pede
  # confirmação porque também publica todos os itens que estão dentro dela.
  def handle_event("zona", %{"kind" => kind, "id" => id, "action" => action}, socket) do
    if kind == "folder" and action == "publicar" do
      {:noreply, assign(socket, :confirm, %{kind: "publish-folder", id: id})}
    else
      {:noreply, update_zone(socket, kind, action, id)}
    end
  end

  def handle_event("confirm_zone", _params, %{assigns: %{confirm: %{kind: "publish-folder", id: id}}} = socket) do
    socket = assign(socket, :confirm, nil)
    {:noreply, update_zone(socket, "folder", "publicar", id)}
  end

  def handle_event("confirm_zone", _params, socket), do: {:noreply, socket}

  # O shell inscreve o morador nos eventos do Ava; esta tela não reage a eles
  # (a listagem se refaz no próximo handle_params), mas precisa ignorar o que
  # não trata.
  @impl true
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.service
      flash={@flash}
      service="ybira"
      current={zone_key(@zona)}
      title={gettext("Documentos")}
      back={shell_back(@folder_rkey, @breadcrumb, @zona)}
      back_label={shell_back_label(@folder_rkey, @breadcrumb)}
    >
      <:actions>
        <div class="row gap-2">
          <.icon_button
            :if={can_create_here?(@current_scope, @folder)}
            name="folder-plus"
            label={gettext("Nova pasta")}
            phx-click="open_modal"
            phx-value-modal="new-folder"
          />
          <.button kind="primary" size="md" class="hide-mobile" navigate={upload_path(@folder_rkey, @return_to)}>
            {gettext("Enviar")}
          </.button>
        </div>
      </:actions>
      <:fab>
        <.fab label={gettext("Enviar")} navigate={upload_path(@folder_rkey, @return_to)} />
      </:fab>

      <.breadcrumb :if={@folder} class="mb-3">
        <:crumb
          :for={crumb <- @crumbs}
          label={crumb.label}
          navigate={crumb[:navigate]}
          current={crumb[:current]}
        />
      </.breadcrumb>

      <% # Linha de contexto da raiz (boards): contagem na praça, ensino na casa.
      %>
      <div :if={is_nil(@folder) and @item_count > 0} class="files-toolbar mb-4">
        <p :if={@zona == :praca} class="type-body-sm text-muted">
          {ngettext("1 item na praça", "%{count} itens na praça", @item_count)}
        </p>
        <p :if={@zona == :casa} class="type-body-sm text-muted">
          {gettext("Só você vê o que está na casa.")}
        </p>
        <.sort_pills :if={@item_count > 1} folder_rkey={@folder_rkey} zona={@zona} sort_key={@sort_key} />
      </div>

      <div :if={@folder} class="files-toolbar mb-4">
        <div class="col gap-1">
          <h2 class="type-h2">{@folder.nome}</h2>
          <p class="type-caption text-muted">{folder_meta(@file_count, @folder.updated_at)}</p>
        </div>
        <div class="row gap-2">
          <.sort_pills :if={@item_count > 1} folder_rkey={@folder_rkey} zona={@zona} sort_key={@sort_key} />
          <.button
            :if={@item_count > 0}
            id="folder-download-zip"
            kind="secondary"
            size="sm"
            icon="download"
            href={~p"/files/folder/#{@folder.rkey}/zip"}
            download
          >
            {gettext("Baixar (.zip)")}
          </.button>
        </div>
      </div>

      <div :if={MapSet.size(@selection) > 0} id="files-selection-toolbar" class="selection-toolbar row between mb-4">
        <span class="selection-toolbar__count">{selection_name(MapSet.size(@selection))}</span>
        <div class="selection-toolbar__actions row gap-2">
          <form id="batch-download-form" method="post" action={~p"/files/batch-download"}>
            <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
            <input
              :for={rkey <- selected_rkeys(@selection, "file")}
              type="hidden"
              name="files[]"
              value={rkey}
            />
            <input
              :for={rkey <- selected_rkeys(@selection, "folder")}
              type="hidden"
              name="folders[]"
              value={rkey}
            />
            <.button type="submit" kind="secondary" size="sm">
              {gettext("Baixar (.zip)")}
            </.button>
          </form>
          <.button
            :if={selection_has_zona?(@selection_zones, :casa)}
            kind="secondary"
            size="sm"
            phx-click="ask_publish_selected"
          >
            {gettext("Publicar na praça")}
          </.button>
          <.button
            :if={selection_has_zona?(@selection_zones, :praca)}
            kind="secondary"
            size="sm"
            phx-click="unpublish_selected"
          >
            {gettext("Voltar para a casa")}
          </.button>
          <.button kind="secondary" size="sm" phx-click="open_move_selected">{gettext("Mover")}</.button>
          <.button kind="danger" size="sm" phx-click="ask_delete_selected">{gettext("Remover")}</.button>
          <.button kind="ghost" size="sm" phx-click="clear_selection">{gettext("Cancelar")}</.button>
        </div>
      </div>

      <div id="ybira-dnd" phx-hook="DnD">
        <ul :if={@folders != []} class="list mb-3">
          <.list_row
            :for={folder <- @folders}
            kind="folder"
            trailing="chevron"
            title={folder.nome}
            meta={folder_row_meta(folder, @folder_counts)}
            navigate={item_path("folder", folder.rkey)}
            draggable="true"
            data-drag-id={folder.rkey}
            data-drag-kind="folder"
            data-drop-folder={drop_folder(@current_scope, folder)}
          >
            <:leading>
              <div class="row gap-2">
                <label :if={own?(@current_scope, folder)} class="selection-checkbox__target">
                  <input
                    type="checkbox"
                    class="selection-checkbox"
                    checked={selected?(@selection, "folder", folder.rkey)}
                    aria-label={gettext("Selecionar %{name}", name: folder.nome)}
                    phx-click="toggle_selection"
                    phx-value-kind="folder"
                    phx-value-id={folder.rkey}
                  />
                </label>
                <span
                  :if={@has_selectable? and not own?(@current_scope, folder)}
                  class="selection-checkbox__spacer"
                  aria-hidden="true"
                >
                </span>
                <.service_square mark="ybira" />
              </div>
            </:leading>
            <:actions>
              <.row_menu
                item_kind="folder"
                id={folder.rkey}
                name={folder.nome}
                zona={folder.zona}
                actions={row_actions(folder, @current_scope)}
              />
            </:actions>
          </.list_row>
        </ul>

        <ul id="files" phx-update="stream" class="list">
          <.list_row
            :for={{dom_id, file} <- @streams.files}
            id={dom_id}
            kind="file"
            trailing="kebab"
            title={file.nome}
            meta={file_meta(file, @names, @current_scope.ava.id)}
            navigate={item_path("file", file.rkey)}
            draggable="true"
            data-drag-id={file.rkey}
            data-drag-kind="file"
          >
            <:leading>
              <div class="row gap-2">
                <label :if={own?(@current_scope, file)} class="selection-checkbox__target">
                  <input
                    type="checkbox"
                    class="selection-checkbox"
                    checked={selected?(@selection, "file", file.rkey)}
                    aria-label={gettext("Selecionar %{name}", name: file.nome)}
                    phx-click="toggle_selection"
                    phx-value-kind="file"
                    phx-value-id={file.rkey}
                  />
                </label>
                <span
                  :if={@has_selectable? and not own?(@current_scope, file)}
                  class="selection-checkbox__spacer"
                  aria-hidden="true"
                >
                </span>
                <.service_square mark={file_mark(file.mime)} />
              </div>
            </:leading>
            <:actions>
              <.row_menu
                item_kind="file"
                id={file.rkey}
                name={file.nome}
                zona={file.zona}
                actions={row_actions(file, @current_scope)}
              />
            </:actions>
          </.list_row>
        </ul>
      </div>

      <div :if={@next_cursor} id="load-more" phx-viewport-bottom="load_more" class="list-row" aria-hidden="true">
        <span class="service-square service-square--neutral skeleton"></span>
        <span class="skeleton skeleton--line flex-1"></span>
      </div>

      <% {empty_title, empty_body} = empty_copy(@zona, @folder, @current_scope) %>

      <.empty_state :if={@item_count == 0} icon="folder" title={empty_title} body={empty_body}>
        <:action :if={@zona == :casa and (is_nil(@folder) or own?(@current_scope, @folder))}>
          <.button kind="primary" size="md" navigate={upload_path(@folder_rkey, @return_to)}>
            {gettext("Enviar um arquivo")}
          </.button>
        </:action>
      </.empty_state>

      <.dialog id="new-folder-modal" show={@modal == "new-folder"} on_cancel={JS.push("close_modal")}>
        <h2 id="new-folder-modal-title" class="type-h3 mb-4">{gettext("Nova pasta")}</h2>
        <form id="create-folder-form" phx-submit="create_folder" phx-auto-recover="ignore" class="col gap-4">
          <.field
            label={gettext("Nome da pasta")}
            name="folder[name]"
            id="new_folder_name"
            placeholder={gettext("ex.: Documentos")}
            required
            autofocus
          />
          <p class="type-body-sm text-muted">
            {gettext("A pasta nasce na sua casa. Para todos verem, publique na praça depois.")}
          </p>
          <div class="row gap-3">
            <.button kind="secondary" size="md" class="flex-1" phx-click="close_modal">
              {gettext("Cancelar")}
            </.button>
            <.button type="submit" kind="primary" size="md" class="flex-1">{gettext("Criar")}</.button>
          </div>
        </form>
      </.dialog>

      <.dialog id="rename-modal" show={@modal == "rename"} on_cancel={JS.push("close_modal")}>
        <h2 id="rename-modal-title" class="type-h3 mb-4">{gettext("Renomear")}</h2>
        <form id="rename-form" :if={@rename_target} phx-submit="rename_item" phx-auto-recover="ignore" class="col gap-4">
          <.field
            label={gettext("Novo nome")}
            name="folder[name]"
            id="rename_name"
            value={@rename_target.name}
            required
            autofocus
          />
          <div class="row gap-3">
            <.button kind="secondary" size="md" class="flex-1" phx-click="close_modal">
              {gettext("Cancelar")}
            </.button>
            <.button type="submit" kind="primary" size="md" class="flex-1">{gettext("Renomear")}</.button>
          </div>
        </form>
      </.dialog>

      <.dialog id="move-modal" show={@modal == "move"} on_cancel={JS.push("close_modal")}>
        <h2 id="move-modal-title" class="type-h3 mb-1">{gettext("Mover para...")}</h2>
        <p :if={@move_target} class="type-body-sm text-muted mb-4">{@move_target.name}</p>
        <ul :if={@move_target} class="list move-tree__destinations">
          <li>
            <button
              type="button"
              class="list-row"
              phx-click={move_command(@move_target, nil)}
            >
              <.service_square mark="casa" />
              <span class="list-row__body type-label">{gettext("Início (raiz)")}</span>
            </button>
          </li>
          <li :if={@move_tree != []} class="move-tree__container">
            <.move_folder_tree nodes={@move_tree} move_target={@move_target} />
          </li>
        </ul>
        <.button kind="secondary" size="md" class="w-full mt-4" phx-click="close_modal">
          {gettext("Cancelar")}
        </.button>
      </.dialog>

      <.dialog
        id="confirm-remove"
        show={@confirm != nil}
        kind={confirm_kind(@confirm)}
        title={confirm_title(@confirm)}
        body={confirm_body(@confirm)}
        cancel_label={confirm_cancel_label(@confirm)}
        confirm_label={confirm_label(@confirm)}
        on_confirm={confirm_event(@confirm)}
        on_cancel={JS.push("close_modal")}
      />
    </Layouts.service>
    """
  end

  attr :folder_rkey, :string, default: nil
  attr :sort_key, :string, required: true
  attr :zona, :atom, required: true

  defp sort_pills(assigns) do
    ~H"""
    <nav id="files-sort" class="sort-pills" aria-label={gettext("Ordenar itens")}>
      <.link
        :for={{key, label} <- sort_options()}
        id={"files-sort-#{key}"}
        patch={listing_path(@folder_rkey, @zona, key)}
        class={sort_pill_class(@sort_key, key)}
        aria-current={(@sort_key == key && "true") || nil}
      >
        {label}
      </.link>
    </nav>
    """
  end

  # Menu de ações da linha (actions_menu: sheet no mobile, popover no desktop,
  # spec 4.3). A ordem é a do spec 6.2; quais itens aparecem vem de
  # `row_actions/2`.
  attr :item_kind, :string, required: true
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :zona, :atom, required: true
  attr :actions, :list, required: true

  defp row_menu(assigns) do
    ~H"""
    <.actions_menu
      id={"item-#{@item_kind}-#{@id}"}
      label={gettext("Mais opções para %{name}", name: @name)}
      title={menu_title(@item_kind)}
    >
      <:item :if={:abrir in @actions} icon={@item_kind} navigate={item_path(@item_kind, @id)}>
        {gettext("Abrir")}
      </:item>
      <:item :if={:baixar in @actions} icon="download" href={~p"/files/#{@id}"} download>
        {gettext("Baixar")}
      </:item>
      <:item :if={:baixar_zip in @actions} icon="download" href={~p"/files/folder/#{@id}/zip"} download>
        {gettext("Baixar (.zip)")}
      </:item>
      <:item
        :if={:publicar in @actions}
        icon="share"
        click={JS.push("zona", value: %{kind: @item_kind, id: @id, action: "publicar", name: @name})}
      >
        {if @item_kind == "folder", do: gettext("Publicar pasta e conteúdo na praça"), else: gettext("Publicar na praça")}
      </:item>
      <:item
        :if={:voltar in @actions}
        icon="casa"
        click={JS.push("zona", value: %{kind: @item_kind, id: @id, action: "voltar"})}
      >
        {gettext("Voltar para a casa")}
      </:item>
      <:item
        :if={:mover in @actions}
        icon="move"
        click={JS.push("open_move", value: %{kind: @item_kind, id: @id, name: @name})}
      >
        {gettext("Mover")}
      </:item>
      <:item
        :if={:renomear in @actions}
        icon="pencil"
        click={JS.push("open_rename", value: %{kind: @item_kind, id: @id, name: @name})}
      >
        {gettext("Renomear")}
      </:item>
      <:item
        :if={:remover in @actions}
        icon="trash"
        kind="danger"
        click={JS.push("ask_delete", value: %{kind: @item_kind, id: @id, name: @name})}
      >
        {gettext("Remover")}
      </:item>
    </.actions_menu>
    """
  end

  attr :nodes, :list, required: true
  attr :move_target, :map, required: true
  attr :depth, :integer, default: 0

  defp move_folder_tree(assigns) do
    assigns = assign(assigns, :tree_class, if(assigns.depth == 0, do: "move-tree", else: "move-tree move-tree--nested"))

    ~H"""
    <ul class={@tree_class} role="group">
      <li :for={node <- @nodes} class="move-tree__node">
        <.list_row kind="folder" tag="div" title={node.folder.nome} class="move-tree__row">
          <:leading><.service_square mark="ybira" /></:leading>
          <:actions>
            <.button
              kind="ghost"
              size="sm"
              phx-click={move_command(@move_target, node.folder.rkey)}
            >
              {gettext("Mover")}
            </.button>
          </:actions>
        </.list_row>
        <.move_folder_tree
          :if={node.children != []}
          nodes={node.children}
          move_target={@move_target}
          depth={@depth + 1}
        />
      </li>
    </ul>
    """
  end
end
