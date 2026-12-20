defmodule TainaWeb.Files.ViewModel do
  @moduledoc false

  use Gettext, backend: TainaWeb.Gettext

  use Phoenix.VerifiedRoutes,
    endpoint: TainaWeb.Endpoint,
    router: TainaWeb.Router,
    statics: TainaWeb.static_paths()

  import TainaWeb.CoreComponents, only: [file_kind: 1, format_bytes: 1, person_name: 1, relative_time: 1]
  import TainaWeb.UI.Navigation, only: [back_label: 1]

  alias Phoenix.LiveView.JS
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder

  def base_meta(file), do: "#{file_kind(file.mime)}, #{format_bytes(file.tamanho)}"

  def can_create_here?(_scope, nil), do: true
  def can_create_here?(scope, folder), do: own?(scope, folder)

  def crumbs(zona, []) do
    [%{label: zone_label(zona), current: true}]
  end

  def crumbs(zona, chain) do
    zone = %{label: zone_label(zona), navigate: zone_path(zona)}

    links =
      for folder <- Enum.drop(chain, -1) do
        %{label: folder.nome, navigate: ~p"/documentos/pasta/#{folder.rkey}"}
      end

    current = chain |> List.last() |> then(&%{label: &1.nome, current: true})

    Enum.reverse([current | Enum.reverse(links, [zone])])
  end

  def drop_folder(scope, folder) do
    if own?(scope, folder), do: folder.rkey
  end

  def empty_copy(:praca, nil, _scope),
    do:
      {gettext("A praça está vazia"),
       gettext("Quando alguém publicar um arquivo na praça, ele aparece aqui para toda a comunidade.")}

  def empty_copy(:praca, _folder, _scope),
    do: {gettext("Nada na praça desta pasta"), gettext("O que esta pasta guardar de comum aparece aqui.")}

  def empty_copy(:casa, nil, _scope),
    do: {gettext("Sua casa está vazia"), gettext("Envie um arquivo. Ele fica só com você até você publicar na praça.")}

  def empty_copy(:casa, folder, scope) do
    if own?(scope, folder) do
      {gettext("Nada nesta pasta"), gettext("Envie um arquivo. Ele fica só com você até você publicar na praça.")}
    else
      {gettext("Nada para você nesta pasta"), gettext("Só aparece o que a pessoa deixar você ver.")}
    end
  end

  def excluded_move_folder_ids("folder", rkey, folders) do
    case Enum.find(folders, &(&1.rkey == rkey)) do
      nil -> MapSet.new()
      folder -> folder_exclusions(folders, [folder.id])
    end
  end

  def excluded_move_folder_ids(_kind, _rkey, _folders), do: MapSet.new()

  def file_meta(file, names, ava_id) do
    [base_meta(file), ownership_or_sender(file, names, ava_id)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  def folder_exclusions(folders, root_ids) do
    children = Enum.group_by(folders, & &1.parent_id)

    Enum.reduce(root_ids, MapSet.new(), fn root_id, excluded ->
      root_id
      |> folder_subtree_ids(children)
      |> Enum.reduce(excluded, &MapSet.put(&2, &1))
    end)
  end

  def folder_meta(file_count, updated_at) do
    ngettext("1 arquivo, atualizado %{when}", "%{count} arquivos, atualizados %{when}", file_count,
      when: relative_time(updated_at)
    )
  end

  def folder_row_meta(folder, counts) do
    case Map.get(counts, folder.id) do
      nil -> gettext("Pasta")
      count -> ngettext("Pasta, %{count} item", "Pasta, %{count} itens", count, count: count)
    end
  end

  defp folder_subtree_ids(folder_id, children) do
    descendants =
      children
      |> Map.get(folder_id, [])
      |> Enum.flat_map(&folder_subtree_ids(&1.id, children))

    [folder_id | descendants]
  end

  def folder_tree(folders, excluded_ids) do
    folders
    |> Enum.reject(&MapSet.member?(excluded_ids, &1.id))
    |> Enum.group_by(& &1.parent_id)
    |> folder_tree_nodes(nil)
  end

  defp folder_tree_nodes(children, parent_id) do
    children
    |> Map.get(parent_id, [])
    |> Enum.sort_by(&String.downcase(&1.nome))
    |> Enum.map(fn folder ->
      %{folder: folder, children: folder_tree_nodes(children, folder.id)}
    end)
  end

  def item_path("file", rkey), do: ~p"/documentos/#{rkey}"
  def item_path("folder", rkey), do: ~p"/documentos/pasta/#{rkey}"

  def listing_path(nil, zona, sort_key) do
    zona |> zone_path() |> maybe_append_sort_query(sort_key)
  end

  def listing_path(folder_rkey, _zona, sort_key) do
    maybe_append_sort_query(~p"/documentos/pasta/#{folder_rkey}", sort_key)
  end

  defp maybe_append_sort_query(path, "nome"), do: path <> "?ordem=nome"
  defp maybe_append_sort_query(path, "tamanho"), do: path <> "?ordem=tamanho"
  defp maybe_append_sort_query(path, _other), do: path

  def menu_title("file"), do: gettext("Ações do arquivo")
  def menu_title("folder"), do: gettext("Ações da pasta")

  def move_command(%{kind: "selection"}, target), do: JS.push("move_selected", value: %{target: target || ""})

  def move_command(%{kind: kind, id: id}, target),
    do: JS.push("move_item", value: %{kind: kind, id: id, target: target || ""})

  def name_map(members), do: Map.new(members, &{&1.id, person_name(&1)})

  def normalize_target(target) when target in [nil, ""], do: nil
  def normalize_target(target), do: target

  def own?(scope, item), do: scope.ava.id == item.dono_id

  defp own_actions(item, scope, base) do
    if own?(scope, item) do
      Enum.reverse([:remover, :renomear, :mover, zona_action(item.zona) | Enum.reverse(base)])
    else
      base
    end
  end

  defp ownership_or_sender(%{zona: :casa, dono_id: dono_id}, _names, dono_id), do: gettext("só você")
  defp ownership_or_sender(%{dono_id: dono_id}, _names, dono_id), do: gettext("enviado por você")

  defp ownership_or_sender(file, names, _ava_id) do
    case Map.get(names, file.dono_id) do
      nil -> nil
      name -> gettext("enviado por %{name}", name: name)
    end
  end

  def parent_of([_current]), do: nil
  def parent_of(path), do: Enum.at(path, -2)

  def parse_sort("nome"), do: {"nome", {:name, :asc}}
  def parse_sort("tamanho"), do: {"tamanho", {:size, :desc}}
  def parse_sort(_other), do: {"recentes", {:date, :desc}}

  def row_actions(%File{} = file, scope), do: own_actions(file, scope, [:abrir, :baixar])
  def row_actions(%Folder{} = folder, scope), do: own_actions(folder, scope, [:abrir, :baixar_zip])

  def selected?(selection, kind, id), do: MapSet.member?(selection, {kind, id})

  def selected_rkeys(selection, kind) when kind in ["file", "folder"] do
    selection
    |> Enum.flat_map(fn
      {^kind, rkey} -> [rkey]
      _other -> []
    end)
    |> Enum.sort()
  end

  def selected_folder_ids(items) do
    for %{kind: "folder", item: %Folder{id: id}} <- items, do: id
  end

  def selection_name(1), do: gettext("1 item selecionado")
  def selection_name(count), do: gettext("%{count} itens selecionados", count: count)

  def selection_has_folder?(selection), do: Enum.any?(selection, fn {kind, _id} -> kind == "folder" end)

  def selection_has_zona?(selection_zones, zona),
    do: Enum.any?(selection_zones, fn {_key, item_zona} -> item_zona == zona end)

  def selection_items_for_zona(selection, selection_zones, zona) do
    selection
    |> Enum.filter(fn {kind, id} -> Map.get(selection_zones, {kind, id}) == zona end)
    |> MapSet.new()
  end

  def shell_back(nil, _breadcrumb, _zona), do: ~p"/"

  def shell_back(_folder_rkey, breadcrumb, zona) do
    case parent_of(breadcrumb) do
      %{rkey: parent_rkey} -> ~p"/documentos/pasta/#{parent_rkey}"
      _no_parent -> zone_path(zona)
    end
  end

  def confirm_title(%{kind: "publish-folder"}), do: gettext("Publicar pasta e conteúdo na praça?")

  def confirm_title(%{kind: "selection-delete", count: count}),
    do: ngettext("Remover 1 item?", "Remover %{count} itens?", count, count: count)

  def confirm_title(%{kind: "selection-publish", count: count}),
    do: ngettext("Publicar 1 item na praça?", "Publicar %{count} itens na praça?", count, count: count)

  def confirm_title(%{name: name}), do: gettext("Remover %{name}?", name: name)
  def confirm_title(_confirm), do: nil

  def shell_back_label(nil, _breadcrumb), do: nil

  def shell_back_label(_folder_rkey, breadcrumb) do
    case parent_of(breadcrumb) do
      %{nome: nome} -> back_label(nome)
      _no_parent -> nil
    end
  end

  def sort_options do
    [
      {"recentes", gettext("Recentes")},
      {"nome", gettext("Nome")},
      {"tamanho", gettext("Tamanho")}
    ]
  end

  def sort_pill_class(current, current), do: "sort-pills__item sort-pills__item--active"
  def sort_pill_class(_current, _key), do: "sort-pills__item"

  def sort_selection(selection), do: Enum.sort(selection)

  def toggle_selection(selection, item) do
    if MapSet.member?(selection, item), do: MapSet.delete(selection, item), else: MapSet.put(selection, item)
  end

  def toggle_selection_zona(selection_zones, key, zona) do
    if Map.has_key?(selection_zones, key),
      do: Map.delete(selection_zones, key),
      else: Map.put(selection_zones, key, zona)
  end

  def upload_path(folder_id, return_to) do
    params = [return_to: return_to] ++ if(folder_id, do: [pasta: folder_id], else: [])
    ~p"/documentos/enviar?#{params}"
  end

  def zona_action(:casa), do: :publicar
  def zona_action(:praca), do: :voltar

  def zona_flash("publicar", :ok), do: gettext("Publicado na praça.")
  def zona_flash("publicar", :error), do: gettext("Não foi possível publicar na praça.")
  def zona_flash("voltar", :ok), do: gettext("Tirado da praça.")
  def zona_flash("voltar", :error), do: gettext("Não foi possível tirar da praça.")

  def zone_key(:praca), do: "praca"
  def zone_key(_casa), do: "casa"

  def zone_label(:praca), do: gettext("Praça")
  def zone_label(:casa), do: gettext("Casa")

  def zone_of(live_action, _folder) when live_action in [:praca, :casa], do: live_action
  def zone_of(_folder_action, folder), do: folder.zona

  def zone_path(:praca), do: ~p"/documentos/praca"
  def zone_path(:casa), do: ~p"/documentos"

  def page_title(folder), do: (folder && folder.nome) || gettext("Documentos")

  def confirm_body(%{kind: "publish-folder"}),
    do: gettext("Os arquivos e as pastas dentro dela também ficarão visíveis para toda a comunidade.")

  def confirm_body(%{kind: "selection-delete"}),
    do: gettext("Os itens vão para a lixeira. As pastas levam o que está dentro delas.")

  def confirm_body(%{kind: "selection-publish", has_folder?: true}),
    do:
      gettext(
        "Todos os moradores vão poder ver e baixar estes itens. As pastas selecionadas também publicam tudo o que está dentro delas."
      )

  def confirm_body(%{kind: "selection-publish"}),
    do: gettext("Todos os moradores vão poder ver e baixar estes itens. Você pode voltar para a casa depois.")

  def confirm_body(%{kind: "file"}), do: gettext("O arquivo vai para a lixeira e some de vez depois de 30 dias.")

  def confirm_body(%{kind: "folder"}),
    do: gettext("A pasta e o que tem dentro vão para a lixeira e somem de vez depois de 30 dias.")

  def confirm_body(_confirm), do: nil

  def confirm_kind(%{kind: "publish-folder"}), do: "confirm"
  def confirm_kind(%{kind: "selection-publish"}), do: "confirm"
  def confirm_kind(_confirm), do: "destructive"

  def confirm_event(%{kind: "publish-folder"}), do: "confirm_zone"
  def confirm_event(%{kind: "selection-publish"}), do: "confirm_publish_selected"
  def confirm_event(%{kind: "selection-delete"}), do: "confirm_delete_selected"
  def confirm_event(_confirm), do: "confirm_delete"

  def confirm_label(%{kind: "publish-folder"}), do: gettext("Publicar tudo")
  def confirm_label(%{kind: "selection-publish"}), do: gettext("Publicar")
  def confirm_label(_confirm), do: nil

  def confirm_cancel_label(%{kind: kind}) when kind in ["publish-folder", "selection-publish"],
    do: gettext("Deixar na casa")

  def confirm_cancel_label(_confirm), do: nil

  def selection_flash(_action, 0, 0), do: nil

  def selection_flash(action, succeeded, 0) do
    message =
      case action do
        :move ->
          ngettext("1 item movido.", "%{count} itens movidos.", succeeded, count: succeeded)

        :delete ->
          ngettext("1 item enviado para a lixeira.", "%{count} itens enviados para a lixeira.", succeeded,
            count: succeeded
          )

        :publish ->
          ngettext("1 item publicado na praça.", "%{count} itens publicados na praça.", succeeded, count: succeeded)

        :unpublish ->
          ngettext("1 item tirado da praça.", "%{count} itens tirados da praça.", succeeded, count: succeeded)
      end

    {:info, message}
  end

  def selection_flash(action, succeeded, failed) do
    success =
      case action do
        :move ->
          ngettext("1 item movido", "%{count} itens movidos", succeeded, count: succeeded)

        :delete ->
          ngettext("1 item enviado para a lixeira", "%{count} itens enviados para a lixeira", succeeded, count: succeeded)

        :publish ->
          ngettext("1 item publicado na praça", "%{count} itens publicados na praça", succeeded, count: succeeded)

        :unpublish ->
          ngettext("1 item tirado da praça", "%{count} itens tirados da praça", succeeded, count: succeeded)
      end

    {:error, gettext("%{success}; %{count} não puderam ser concluídos.", success: success, count: failed)}
  end
end
