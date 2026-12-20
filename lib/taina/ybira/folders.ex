defmodule Taina.Ybira.Folders do
  @moduledoc false
  import Ecto.Query

  alias Taina.Keys
  alias Taina.Repo
  alias Taina.Ybira.Files
  alias Ypy.Maraca.Policy
  alias Ypy.Maraca.Store
  alias Ypy.Scope
  alias Ypy.Ybira, as: Kernel
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder
  alias Ypy.Ybira.Queries, as: KernelQueries
  alias Ypy.Ybira.Store, as: KernelStore

  @default_limit 50
  @tipo_file "ypy.file.v0"
  @tipo_folder "ypy.folder.v0"
  @folder_path_max_depth 32
  @sort_fields ~W(date name size)a
  @sort_dirs ~W(asc desc)a

  def create_folder(%Scope{} = scope, %{} = attrs) do
    Repo.with_scope(scope, fn ->
      Kernel.criar_pasta(Repo, Keys.new(), scope, fetch_attr(attrs, :name), parent: fetch_attr(attrs, :parent_rkey))
    end)
  end

  defp fetch_attr(attrs, key) do
    Map.get(attrs, key) || Map.get(attrs, to_string(key))
  end

  def folder_item_counts(%Scope{} = scope, folder_ids) when is_list(folder_ids) do
    ids = folder_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids == [] do
      {:ok, %{}}
    else
      Repo.with_scope(scope, fn -> {:ok, sum_counts(scope, ids)} end)
    end
  end

  def folder_path(%Scope{} = scope, folder_rkey) when is_binary(folder_rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, rows} <- folder_chain(folder_rkey) do
        {:ok, readable_chain(scope, rows)}
      end
    end)
  end

  def get_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.get_folder(Repo, scope, rkey) end)
  end

  def list_folder_contents(%Scope{} = scope, folder_rkey \\ nil, opts \\ []) do
    sort = normalize_sort(Keyword.get(opts, :sort))
    limit = Keyword.get(opts, :limit, @default_limit)
    offset = Keyword.get(opts, :offset, 0)
    zona = Keyword.get(opts, :zona)

    Repo.with_scope(scope, fn ->
      with {:ok, folder} <- resolve_folder(scope, folder_rkey) do
        folders =
          scope
          |> folders_query(folder && folder.id)
          |> maybe_filter_zone(root_listing_zone(folder, zona))
          |> apply_folder_sort(sort)
          # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
          |> Repo.all()

        {files, next_cursor} =
          scope
          |> Files.files_query(folder)
          |> maybe_filter_zone(root_listing_zone(folder, zona))
          |> apply_file_sort(sort)
          |> paginate_offset(limit, offset)

        {:ok, %{folders: folders, files: files, next_cursor: next_cursor}}
      end
    end)
  end

  def list_folders(%Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      {:ok, Kernel.list_folders(Repo, scope, [])}
    end)
  end

  def move_folder(%Scope{} = scope, rkey, new_parent_rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn ->
      with {:ok, folder} <- fetch_owned_folder(scope, rkey),
           {:ok, new_parent_id} <- resolve_owned_folder_id(scope, new_parent_rkey),
           :ok <- ensure_acyclic(folder.id, new_parent_id) do
        Repo.update(Folder.changeset(folder, %{parent_id: new_parent_id}))
      end
    end)
  end

  def publicar_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> change_folder_tree_zone(scope, rkey, :publicar) end)
  end

  def rename_folder(%Scope{} = scope, rkey, new_name) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> Kernel.renomear(Repo, Keys.new(), scope, @tipo_folder, rkey, new_name) end)
  end

  defp change_folder_tree_zone(scope, rkey, action) do
    with {:ok, folder} <- change_zone(scope, @tipo_folder, rkey, action),
         {:ok, folder_rkeys, file_rkeys} <- folder_tree_items(scope, folder),
         :ok <- change_tree_items(scope, action, folder_rkeys, file_rkeys) do
      {:ok, folder}
    end
  end

  defp change_tree_items(scope, action, folder_rkeys, file_rkeys) do
    items = Enum.map(folder_rkeys, &{@tipo_folder, &1}) ++ Enum.map(file_rkeys, &{@tipo_file, &1})

    Enum.reduce_while(items, :ok, fn {kind, rkey}, :ok ->
      case change_zone(scope, kind, rkey, action) do
        {:ok, _item} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp change_zone(scope, kind, rkey, :publicar), do: Kernel.publicar(Repo, Keys.new(), scope, kind, rkey)

  defp change_zone(scope, kind, rkey, :tirar), do: Kernel.tirar_da_praca(Repo, Keys.new(), scope, kind, rkey)

  defp counts_by(%Scope{} = scope, :folder, parent_ids) do
    scope
    |> folders_by_parent(parent_ids)
    |> group_by([p], p.parent_id)
    |> select([p], {p.parent_id, count(p.id)})
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    |> Repo.all()
    |> Map.new()
  end

  defp counts_by(%Scope{} = scope, :file, parent_ids) do
    scope
    |> Files.base()
    |> where([f], f.folder_id in ^parent_ids)
    |> group_by([f], f.folder_id)
    |> select([f], {f.folder_id, count(f.id)})
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    |> Repo.all()
    |> Map.new()
  end

  defp descendant_folder_ids(parent_id, folders) do
    folders
    |> Enum.filter(&(&1.parent_id == parent_id))
    |> Enum.flat_map(fn folder -> [folder.id | descendant_folder_ids(folder.id, folders)] end)
  end

  defp folder_chain(folder_rkey) do
    statement = """
    WITH RECURSIVE chain AS (
      SELECT f.id, f.parent_id, f.rkey, f.nome, f.dono_id, f.zona, 0 AS depth
      FROM ybira_folders f
      WHERE f.rkey = $1 AND f.apagado_em IS NULL
      UNION ALL
      SELECT p.id, p.parent_id, p.rkey, p.nome, p.dono_id, p.zona, c.depth + 1
      FROM ybira_folders p
      JOIN chain c ON p.id = c.parent_id AND c.depth < $2
      WHERE p.apagado_em IS NULL
    )
    SELECT rkey, nome, dono_id, zona FROM chain ORDER BY depth ASC
    """

    case Repo.query(statement, [folder_rkey, @folder_path_max_depth]) do
      {:ok, %{rows: rows}} ->
        rows
        |> Enum.map(fn [rkey, nome, dono_id, zona] ->
          %{rkey: rkey, nome: nome, dono_id: dono_id, zona: zona_atom(zona)}
        end)
        |> case do
          [] -> {:error, :not_found}
          rows -> {:ok, rows}
        end

      {:error, _reason} = error ->
        error
    end
  end

  def folder_rkey_visivel(%Scope{} = scope, folder_id) do
    case Repo.one(from(p in Folder, where: p.id == ^folder_id and is_nil(p.apagado_em))) do
      nil -> {:error, :not_found}
      folder -> if readable?(scope, folder), do: {:ok, folder.rkey}, else: {:error, :forbidden}
    end
  end

  defp folder_tree_items(scope, root_folder) do
    folders =
      Repo.all(
        from(f in Folder,
          where: f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and is_nil(f.apagado_em)
        )
      )

    descendant_ids = descendant_folder_ids(root_folder.id, folders)
    folders_by_id = Map.new(folders, &{&1.id, &1})
    folder_rkeys = Enum.map(descendant_ids, &Map.fetch!(folders_by_id, &1).rkey)
    folder_ids = [root_folder.id | descendant_ids]

    file_rkeys =
      Repo.all(
        from(f in File,
          where:
            f.tekoa_id == ^scope.tekoa.id and f.dono_id == ^scope.ava.id and f.folder_id in ^folder_ids and
              is_nil(f.apagado_em),
          select: f.rkey
        )
      )

    {:ok, folder_rkeys, file_rkeys}
  end

  defp folders_by_parent(%Scope{} = scope, parent_ids) do
    KernelQueries.readable_folder(
      from(p in Folder,
        where: p.tekoa_id == ^scope.tekoa.id and p.parent_id in ^parent_ids and is_nil(p.apagado_em)
      ),
      scope
    )
  end

  defp folders_query(%Scope{} = scope, nil) do
    KernelQueries.readable_folder(
      from(p in Folder, where: p.tekoa_id == ^scope.tekoa.id and is_nil(p.parent_id) and is_nil(p.apagado_em)),
      scope
    )
  end

  defp folders_query(%Scope{} = scope, parent_id) do
    KernelQueries.readable_folder(
      from(p in Folder, where: p.tekoa_id == ^scope.tekoa.id and p.parent_id == ^parent_id and is_nil(p.apagado_em)),
      scope
    )
  end

  defp paginate_offset(query, limit, offset) do
    rows =
      query
      |> limit(^(limit + 1))
      |> offset(^offset)
      # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
      |> Repo.all()

    if length(rows) > limit, do: {Enum.take(rows, limit), offset + limit}, else: {rows, nil}
  end

  defp readable_chain(scope, rows) do
    rows
    |> Enum.take_while(&readable?(scope, &1))
    |> Enum.map(&%{rkey: &1.rkey, nome: &1.nome})
    |> Enum.reverse()
  end

  def readable_folder_rkeys(_scope, [], _concessoes), do: %{}

  def readable_folder_rkeys(%Scope{} = scope, folder_ids, concessoes) do
    folders =
      Map.new(
        Repo.all(from(p in Folder, where: p.id in ^folder_ids and is_nil(p.apagado_em))),
        fn p -> {p.id, p} end
      )

    Map.new(folder_ids, fn folder_id ->
      case Map.get(folders, folder_id) do
        nil ->
          {folder_id, nil}

        %Folder{} = folder ->
          readable? = Policy.can_read?(folder.zona, scope.ava.id, folder.dono_id, @tipo_folder, folder.rkey, concessoes)
          {folder_id, if(readable?, do: folder.rkey)}
      end
    end)
  end

  def tirar_folder_da_praca(%Scope{} = scope, rkey) when is_binary(rkey) do
    Repo.with_scope(scope, fn -> change_folder_tree_zone(scope, rkey, :tirar) end)
  end

  defp sum_counts(%Scope{} = scope, ids) do
    folders = counts_by(scope, :folder, ids)
    files = counts_by(scope, :file, ids)

    Map.new(ids, fn id ->
      {id, Map.get(folders, id, 0) + Map.get(files, id, 0)}
    end)
  end

  defp zona_atom("casa"), do: :casa

  defp zona_atom("praca"), do: :praca

  defp maybe_filter_zone(query, nil), do: query

  defp maybe_filter_zone(query, zona), do: where(query, [item], item.zona == ^zona)

  defp root_listing_zone(nil, zona), do: zona

  defp root_listing_zone(_folder, _zona), do: nil

  defp readable?(scope, row) do
    concessoes = Store.concessoes_ativas(Repo, scope.tekoa.id, scope.ava.id)
    Policy.can_read?(row.zona, scope.ava.id, row.dono_id, @tipo_folder, row.rkey, concessoes)
  end

  defp resolve_folder(_scope, nil), do: {:ok, nil}

  defp resolve_folder(%Scope{} = scope, rkey) when is_binary(rkey) do
    case KernelStore.get_folder(Repo, scope.tekoa.id, rkey) do
      nil -> {:error, :not_found}
      folder -> {:ok, folder}
    end
  end

  defp resolve_owned_folder_id(_scope, nil), do: {:ok, nil}

  defp resolve_owned_folder_id(%Scope{} = scope, rkey) when is_binary(rkey) do
    case KernelStore.get_folder(Repo, scope.tekoa.id, rkey) do
      nil -> {:error, :not_found}
      folder -> if scope.ava.id == folder.dono_id, do: {:ok, folder.id}, else: {:error, :not_found}
    end
  end

  def fetch_owned_folder(%Scope{} = scope, rkey) do
    case KernelStore.get_folder(Repo, scope.tekoa.id, rkey) do
      nil -> {:error, :not_found}
      folder -> if scope.ava.id == folder.dono_id, do: {:ok, folder}, else: {:error, :not_found}
    end
  end

  defp ensure_acyclic(_folder_id, nil), do: :ok

  defp ensure_acyclic(folder_id, new_parent_id) do
    case ancestor_or_self?(new_parent_id, folder_id) do
      {:ok, true} -> {:error, :circular_reference}
      {:ok, false} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp ancestor_or_self?(start_id, folder_id) do
    case Repo.query(
           """
           WITH RECURSIVE ancestors AS (
             SELECT id, parent_id FROM ybira_folders WHERE id = $1
             UNION ALL
             SELECT f.id, f.parent_id FROM ybira_folders f
             JOIN ancestors a ON f.id = a.parent_id
           )
           SELECT count(*) FROM ancestors WHERE id = $2
           """,
           [start_id, folder_id]
         ) do
      {:ok, %{rows: [[count]]}} -> {:ok, count > 0}
      {:error, _reason} = error -> error
    end
  end

  defp normalize_sort({field, dir}) when field in @sort_fields and dir in @sort_dirs, do: {field, dir}

  defp normalize_sort(_other), do: {:date, :desc}

  defp order_by_name(query, dir) do
    query
    |> exclude(:order_by)
    |> order_by([row], [{^dir, fragment("LOWER(?)", row.nome)}, {^dir, row.rkey}])
  end

  defp apply_file_sort(query, {:name, dir}), do: order_by_name(query, dir)

  defp apply_file_sort(query, {:size, dir}) do
    query
    |> exclude(:order_by)
    |> order_by([f], [{^dir, f.tamanho}, {^dir, f.rkey}])
  end

  defp apply_file_sort(query, {:date, dir}) do
    query
    |> exclude(:order_by)
    |> order_by([f], [{^dir, f.inserted_at}, {^dir, f.rkey}])
  end

  defp apply_folder_sort(query, {:name, dir}), do: order_by_name(query, dir)

  defp apply_folder_sort(query, {:date, dir}) do
    query
    |> exclude(:order_by)
    |> order_by([p], [{^dir, p.inserted_at}, {^dir, p.rkey}])
  end

  defp apply_folder_sort(query, {:size, _dir}), do: order_by_name(query, :asc)
end
