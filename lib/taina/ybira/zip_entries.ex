defmodule Taina.Ybira.ZipEntries do
  @moduledoc """
  Coleta os arquivos que o morador pode baixar em um pacote ZIP.

  A autorizacao e a mesma das listagens: pastas e arquivos passam pelas
  queries legiveis do Ybira, com `tekoa_id`, zona e concessao ativa. Nada da
  lixeira, de outra comunidade ou da casa alheia entra no pacote.
  """

  import Ecto.Query

  alias Taina.Repo
  alias Taina.Ybira.Files
  alias Taina.Ybira.Folders
  alias Taina.Ybira.Storage
  alias Ypy.Scope
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder
  alias Ypy.Ybira.Queries, as: KernelQueries

  @type archive_name :: String.t()
  @type reason :: :empty | :forbidden | :not_found | :too_large | :too_many_files
  @type result :: {:ok, %{archive_name: archive_name(), entries: [zip_entry()]}} | {:error, reason()}
  @type rkey :: String.t()
  @type scope :: Scope.t()
  @type zip_entry :: map()

  @max_files 200
  @max_bytes 1_073_741_824
  @max_depth 32
  @invalid_path_characters ~r/[\/\\\x00-\x1F\x7F]/

  @doc "Limite de arquivos por pacote."
  def max_files, do: config(:max_files, @max_files)

  @doc "Limite de bytes somados no pacote."
  def max_bytes, do: config(:max_bytes, @max_bytes)

  @doc "Limite de profundidade da arvore de pastas."
  def max_depth, do: config(:max_depth, @max_depth)

  @doc "Os limites ativos do coletor."
  def limits do
    %{max_files: max_files(), max_bytes: max_bytes(), max_depth: max_depth()}
  end

  @doc """
  Coleta a pasta pedida e suas subpastas legiveis para um ZIP.

  Arquivos diretamente dentro da pasta ficam na raiz do pacote; as subpastas
  viram diretorios relativos.
  """
  @spec collect_folder_zip_entries(scope(), rkey()) :: result()
  def collect_folder_zip_entries(%Scope{} = scope, folder_rkey) when is_binary(folder_rkey) do
    with {:ok, folder} <- Folders.get_folder(scope, folder_rkey),
         {:ok, entries} <- folder_entries(scope, folder, "") do
      finish(entries, archive_name(folder.nome, "pasta.zip"))
    end
  end

  @doc """
  Coleta uma selecao de arquivos e pastas para um ZIP.

  Rkeys inexistentes sao ignorados; um item proibido derruba o pedido inteiro
  com `{:error, :forbidden}`. Arquivos ja incluidos por uma pasta selecionada
  entram uma vez so.
  """
  @spec collect_batch_zip_entries(scope(), [rkey()], [rkey()]) :: result()
  def collect_batch_zip_entries(%Scope{} = scope, file_rkeys, folder_rkeys)
      when is_list(file_rkeys) and is_list(folder_rkeys) do
    file_rkeys = normalize_rkeys(file_rkeys)
    folder_rkeys = normalize_rkeys(folder_rkeys)

    with :ok <- ensure_selection(file_rkeys, folder_rkeys),
         {:ok, files} <- selected_files(scope, file_rkeys),
         {:ok, trees} <- selected_folders(scope, folder_rkeys) do
      entries =
        selected_file_entries(files) ++
          Enum.flat_map(trees, & &1.entries)

      entries
      |> dedupe_files()
      |> finish(batch_archive_name(files, trees))
    end
  end

  defp config(key, default) do
    :taina
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end

  defp folder_entries(%Scope{} = scope, %Folder{} = root, root_prefix) do
    Repo.with_scope(scope, fn ->
      folder_paths = scope |> load_folders() |> folder_paths(root, root_prefix)

      entries =
        scope
        |> load_files(Map.keys(folder_paths))
        |> Enum.map(&folder_entry(&1, folder_paths))

      {:ok, entries}
    end)
  end

  defp folder_entry(%File{} = file, folder_paths) do
    %{
      archive_path: archive_path(Map.fetch!(folder_paths, file.folder_id), file.nome),
      file: file
    }
  end

  defp load_folders(%Scope{} = scope) do
    from(p in Folder,
      where: p.tekoa_id == ^scope.tekoa.id and is_nil(p.apagado_em)
    )
    |> KernelQueries.readable_folder(scope)
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    |> Repo.all()
  end

  defp load_files(%Scope{} = scope, folder_ids) do
    from(f in File,
      where: f.tekoa_id == ^scope.tekoa.id and f.folder_id in ^folder_ids and is_nil(f.apagado_em),
      order_by: [asc: f.nome, asc: f.id]
    )
    |> KernelQueries.readable(scope)
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
    |> Repo.all()
  end

  defp folder_paths(folders, %Folder{} = root, root_prefix) do
    children = Enum.group_by(folders, & &1.parent_id)
    walk_folders([{root, root_prefix, 0}], children, %{}, %{})
  end

  defp walk_folders([], _children, _visited, paths), do: paths

  defp walk_folders([{folder, prefix, depth} | rest], children, visited, paths) do
    if Map.has_key?(visited, folder.id) do
      walk_folders(rest, children, visited, paths)
    else
      next = child_folders(children, folder, prefix, depth)

      walk_folders(
        rest ++ next,
        children,
        Map.put(visited, folder.id, true),
        Map.put(paths, folder.id, prefix)
      )
    end
  end

  defp child_folders(children, folder, prefix, depth) do
    if depth >= max_depth() do
      []
    else
      children
      |> Map.get(folder.id, [])
      |> Enum.map(&child_folder_entry(&1, prefix, depth))
    end
  end

  defp child_folder_entry(child, prefix, depth) do
    {child, join_path(prefix, sanitize_segment(child.nome)), depth + 1}
  end

  defp normalize_rkeys(rkeys) do
    rkeys
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.uniq()
  end

  defp ensure_selection([], []), do: {:error, :empty}
  defp ensure_selection(_file_rkeys, _folder_rkeys), do: :ok

  defp selected_files(scope, file_rkeys) do
    file_rkeys
    |> Enum.reduce_while({:ok, []}, fn rkey, {:ok, files} ->
      case Files.get_file(scope, rkey) do
        {:ok, file} -> {:cont, {:ok, [file | files]}}
        {:error, :not_found} -> {:cont, {:ok, files}}
        {:error, :forbidden} -> {:halt, {:error, :forbidden}}
      end
    end)
    |> reverse_ok()
  end

  defp selected_folders(scope, folder_rkeys) do
    folder_rkeys
    |> Enum.reduce_while({:ok, []}, fn rkey, {:ok, trees} ->
      case selected_folder(scope, rkey) do
        {:ok, tree} -> {:cont, {:ok, [tree | trees]}}
        :skip -> {:cont, {:ok, trees}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> reverse_ok()
  end

  defp selected_folder(scope, rkey) do
    case Folders.get_folder(scope, rkey) do
      {:ok, folder} ->
        prefix = sanitize_segment(folder.nome)

        case folder_entries(scope, folder, prefix) do
          {:ok, entries} -> {:ok, %{folder: folder, entries: entries}}
          {:error, reason} -> {:error, reason}
        end

      {:error, :not_found} ->
        :skip

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp reverse_ok({:ok, items}), do: {:ok, Enum.reverse(items)}
  defp reverse_ok(error), do: error

  defp selected_file_entries(files) do
    Enum.map(files, fn %File{} = file ->
      %{archive_path: sanitize_segment(file.nome), file: file}
    end)
  end

  defp dedupe_files(entries) do
    {entries, _ids} =
      Enum.map_reduce(entries, MapSet.new(), fn %{file: file} = entry, ids ->
        if MapSet.member?(ids, file.id) do
          {nil, ids}
        else
          {entry, MapSet.put(ids, file.id)}
        end
      end)

    Enum.reject(entries, &is_nil/1)
  end

  defp finish(entries, archive_name) do
    with :ok <- enforce_count(entries),
         :ok <- enforce_bytes(entries),
         {:ok, entries} <- resolve_blobs(entries) do
      {:ok, %{archive_name: archive_name, entries: dedupe_paths(entries)}}
    end
  end

  defp enforce_count([]), do: {:error, :empty}

  defp enforce_count(entries) do
    if length(entries) > max_files(), do: {:error, :too_many_files}, else: :ok
  end

  defp enforce_bytes(entries) do
    total = Enum.reduce(entries, 0, fn %{file: file}, sum -> sum + (file.tamanho || 0) end)

    if total > max_bytes(), do: {:error, :too_large}, else: :ok
  end

  defp resolve_blobs(entries) do
    entries
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, resolved} ->
      case Storage.blob_path(entry.file) do
        {:ok, path} -> {:cont, {:ok, [Map.put(entry, :blob_path, path) | resolved]}}
        {:error, :not_found} -> {:halt, {:error, :not_found}}
      end
    end)
    |> reverse_ok()
  end

  defp dedupe_paths(entries) do
    {entries, _used} =
      Enum.map_reduce(entries, MapSet.new(), fn %{archive_path: path} = entry, used ->
        unique = unique_path(path, used)
        {%{entry | archive_path: unique}, MapSet.put(used, unique)}
      end)

    entries
  end

  defp unique_path(path, used) do
    if MapSet.member?(used, path), do: unique_path(path, used, 2), else: path
  end

  defp unique_path(path, used, suffix) do
    candidate = suffixed_path(path, suffix)

    if MapSet.member?(used, candidate) do
      unique_path(path, used, suffix + 1)
    else
      candidate
    end
  end

  defp suffixed_path(path, suffix) do
    {directory, name} = split_directory(path)
    extension = Path.extname(name)
    stem = String.slice(name, 0, byte_size(name) - byte_size(extension))
    unique_name = "#{stem} (#{suffix})#{extension}"

    if directory == "", do: unique_name, else: directory <> "/" <> unique_name
  end

  defp split_directory(path) do
    case String.split(path, "/") do
      [name] -> {"", name}
      parts -> {parts |> Enum.drop(-1) |> Enum.join("/"), List.last(parts)}
    end
  end

  defp archive_path("", name), do: sanitize_segment(name)
  defp archive_path(prefix, name), do: join_path(prefix, sanitize_segment(name))

  defp join_path("", segment), do: segment
  defp join_path(prefix, segment), do: prefix <> "/" <> segment

  defp sanitize_segment(segment) when is_binary(segment) do
    case sanitized_name(segment) do
      value when value in ["", ".", ".."] -> "item"
      value -> value
    end
  end

  defp sanitized_name(name) when is_binary(name) do
    name
    |> String.trim(" /\\")
    |> String.replace(@invalid_path_characters, "_")
  end

  defp archive_name(name, fallback) do
    case sanitized_name(name) do
      "" -> fallback
      value when value in [".", ".."] -> "item.zip"
      value -> value <> ".zip"
    end
  end

  defp batch_archive_name([], [%{folder: folder}]) do
    archive_name(folder.nome, "arquivos.zip")
  end

  defp batch_archive_name(_files, _trees), do: "arquivos.zip"
end
