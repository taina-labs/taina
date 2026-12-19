defmodule TainaWeb.API.Serializer do
  @moduledoc """
  As formas do fio que so o box conhece (RFC_005 secao 9): instancia, Tekoa,
  dispositivo, sessao, armazenamento, saude, pedido, concessao e alvo de acesso.

  Arquivo, pasta, pessoa e entrada do mural tem a forma crua no kernel
  (`Ypy.Wire.File`, `Ypy.Wire.Ava`, `Ypy.Wire.Mural`), que e a fonte unica
  dessas formas. O arquivo do produto embala a forma do kernel com os campos
  do produto (`file/2`), sem repeti-los; a pasta ganha o mesmo embrulho
  (`folder/2`), e o `dono` sai resolvido (o `public_id` do dono) em ambas.
  """

  alias Taina.Maraca.DeviceToken
  alias Taina.Ybira
  alias Taina.Ybira.RenditionStatus
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Concessao
  alias Ypy.Maraca.Pedido
  alias Ypy.Maraca.Tekoa
  alias Ypy.Scope
  alias Ypy.Wire
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder

  @type access_target_input :: %{owner: Ava.t(), rkey: String.t(), nome: String.t()}
  @type backup_result :: %{
          required(:state) => Taina.Nhaman.Backup.status_state(),
          required(:at) => DateTime.t() | nil,
          required(:bytes) => non_neg_integer() | nil,
          optional(atom()) => term()
        }
  @type concessao :: Concessao.t()
  @type counts_by_kind :: %{
          photos: non_neg_integer(),
          videos: non_neg_integer(),
          documents: non_neg_integer(),
          others: non_neg_integer()
        }
  @type device_token :: DeviceToken.t()
  @type file :: File.t()
  @type folder :: Folder.t()
  @type job_counts :: %{
          required(:renditions) => non_neg_integer(),
          required(:trash_purge) => non_neg_integer(),
          optional(:backups) => non_neg_integer(),
          optional(:ingest) => non_neg_integer()
        }
  @type json_object :: %{optional(String.t()) => term()}
  @type pedido :: Pedido.t()
  @type public_id :: String.t()
  @type scope :: Scope.t()
  @type storage_stats :: %{
          required(:used_bytes) => non_neg_integer(),
          required(:quota_bytes) => non_neg_integer() | nil,
          optional(:disk_total_bytes) => non_neg_integer() | nil,
          optional(:disk_free_bytes) => non_neg_integer() | nil
        }
  @type tekoa :: Tekoa.t()
  @type trash_stats :: %{count: non_neg_integer(), bytes: non_neg_integer()}

  @doc "O alvo de um pedido de acesso: o dono resolvido, o rkey e o nome."
  @spec access_target(access_target_input()) :: json_object()
  def access_target(%{owner: owner, rkey: rkey, nome: nome}) do
    %{"owner" => Wire.Ava.json(owner), "rkey" => rkey, "name" => nome}
  end

  @doc "A concessao no fio, com as pontas (leitor, dono) quando vieram preload."
  @spec concessao(concessao()) :: json_object()
  def concessao(%Concessao{} = concessao) do
    %{
      "public_id" => concessao.public_id,
      "tipo" => concessao.tipo,
      "recurso" => concessao.recurso,
      "concedida_em" => Wire.at(concessao.concedida_em),
      "revogada_em" => Wire.at(concessao.revogada_em),
      "created_at" => Wire.at(concessao.inserted_at),
      "leitor" => ava_json(concessao.leitor),
      "dono" => ava_json(concessao.dono)
    }
  end

  @doc "O dispositivo no fio: sem o hash, jamais."
  @spec device(device_token()) :: json_object()
  def device(%DeviceToken{} = device), do: device(device, nil)

  @doc "O dispositivo no fio, com a marca da chamada atual quando conhecida."
  @spec device(device_token(), nil | public_id()) :: json_object()
  def device(%DeviceToken{} = device, current_public_id) do
    %{
      "public_id" => device.public_id,
      "name" => device.name,
      "last_used_at" => Wire.at(device.last_used_at),
      "revoked_at" => Wire.at(device.revoked_at),
      "created_at" => Wire.at(device.inserted_at),
      "current" => device.public_id == current_public_id
    }
  end

  @doc """
  O arquivo no fio do produto (contrato review 0.1.0, A): a forma do kernel
  (`Ypy.Wire.File.json/1`, que fica intacta) mais os campos do produto. A
  pasta pai vem resolvida pela regra de leitura, o dono pelo `public_id`
  (`Ybira.donos_public_ids/2`, sem N+1), os metadados de foto (`taken_at`,
  dimensões) e o estado da rendition vem do Jaci -- e valem para TODO
  endpoint que devolve arquivo, inclusive recentes, fotos e lixeira, onde o
  `folder` do kernel chegava sempre nulo.

  Um arquivo sozinho: quatro leituras curtas (metadados, estado, pasta,
  dono). Para lista, use `files/2`, que carrega tudo em lote.
  """
  @spec file(scope(), file()) :: json_object()
  def file(%Scope{} = scope, %File{} = file) do
    # Serialization keeps its map contract; context failures are invariant violations here.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, metadata} = Ybira.photo_metadata(scope, file)
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, donos} = Ybira.donos_public_ids(scope, [file.dono_id])

    file
    |> Wire.File.json()
    |> Map.merge(%{
      "taken_at" => taken_at(metadata["taken_at"]),
      "width" => dimension(metadata["width"]),
      "height" => dimension(metadata["height"]),
      "rendition" => rendition(scope, file),
      "folder" => folder_rkey(scope, file),
      "dono" => Map.get(donos, file.dono_id)
    })
  end

  @doc """
  A pagina de arquivos no fio do produto: os mesmos mapas de `file/2`, com
  as leituras em lote. Uma consulta para os metadados de foto da pagina
  (`where file_id in ...`), uma para as pastas pai distintas, uma para os
  donos distintos; o estado da rendition sai dos metadados que já vieram,
  sem reconsulta. Quem lista muitos arquivos (manifesto, lote, recentes,
  conteúdo, fotos, linha do tempo, lixeira) paga quatro consultas, não
  quatro por arquivo.
  """
  @spec files(scope(), [file()]) :: [json_object()]
  def files(%Scope{} = scope, files) when is_list(files) do
    # Batch serialization has the same contract and invariants as file/2.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, metadata_by_file_id} = Ybira.photos_metadata(scope, Enum.map(files, & &1.id))
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, folder_rkeys} = Ybira.files_folder_rkeys(scope, files)
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, donos} = Ybira.donos_public_ids(scope, Enum.map(files, & &1.dono_id))

    Enum.map(files, fn file ->
      metadata = Map.get(metadata_by_file_id, file.id, %{})

      file
      |> Wire.File.json()
      |> Map.merge(%{
        "taken_at" => taken_at(metadata["taken_at"]),
        "width" => dimension(metadata["width"]),
        "height" => dimension(metadata["height"]),
        "rendition" => file.mime |> RenditionStatus.from_metadata(metadata) |> to_string(),
        "folder" => Map.get(folder_rkeys, file.id),
        "dono" => Map.get(donos, file.dono_id)
      })
    end)
  end

  @doc """
  A pasta no fio do produto: a forma do kernel mais o dono resolvido (o
  `public_id`, `Ybira.donos_public_ids/2`). Sozinha: uma leitura curta.
  Para lista, use `folders/2`.
  """
  @spec folder(scope(), folder()) :: json_object()
  def folder(%Scope{} = scope, %Folder{} = folder) do
    # Folder serialization also returns its map directly.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, donos} = Ybira.donos_public_ids(scope, [folder.dono_id])

    folder
    |> Wire.File.json()
    |> Map.put("dono", Map.get(donos, folder.dono_id))
  end

  @doc """
  A página de pastas no fio do produto: os mesmos mapas de `folder/2`, com
  os donos da página em uma consulta.
  """
  @spec folders(scope(), [folder()]) :: [json_object()]
  def folders(%Scope{} = scope, folders) when is_list(folders) do
    # Batch folder serialization returns maps directly, like folder/2.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, donos} = Ybira.donos_public_ids(scope, Enum.map(folders, & &1.dono_id))

    Enum.map(folders, fn folder ->
      folder
      |> Wire.File.json()
      |> Map.put("dono", Map.get(donos, folder.dono_id))
    end)
  end

  @doc "A instancia: se a caixa ja foi criada, a Tekoa dela, e a versao do box."
  @spec instance(boolean(), nil | tekoa()) :: json_object()
  def instance(bootstrapped?, tekoa) do
    %{"bootstrapped" => bootstrapped?, "tekoa" => tekoa_json(tekoa), "version" => version()}
  end

  @doc "Quem esta agindo: a pessoa, a Tekoa e o dispositivo da chamada."
  @spec me(scope(), nil | device_token()) :: json_object()
  def me(scope, device) do
    %{
      "ava" => Wire.Ava.json(scope.ava),
      "tekoa" => tekoa(scope.tekoa),
      "device" => device_json(device)
    }
  end

  @doc "O pedido de acesso no fio, com as pontas (pedinte, dono) quando vieram preload."
  @spec pedido(pedido()) :: json_object()
  def pedido(%Pedido{} = pedido) do
    %{
      "public_id" => pedido.public_id,
      "tipo" => pedido.tipo,
      "recurso" => pedido.recurso,
      "motivo" => pedido.motivo,
      "status" => to_string(pedido.status),
      "decidido_em" => Wire.at(pedido.decidido_em),
      "created_at" => Wire.at(pedido.inserted_at),
      "pedinte" => ava_json(pedido.pedinte),
      "dono" => ava_json(pedido.dono)
    }
  end

  @doc "A saude da comunidade: armazenamento, jobs em espera e o ultimo backup."
  @spec saude(json_object(), job_counts(), backup_result()) :: json_object()
  def saude(storage_json, jobs, backup) do
    %{"storage" => storage_json, "jobs" => jobs, "backup" => backup_json(backup)}
  end

  @doc "A sessao: o segredo cru volta uma unica vez, aqui."
  @spec session(String.t(), device_token(), scope()) :: json_object()
  def session(token, %DeviceToken{} = device, scope) do
    %{
      "token" => token,
      "device" => device(device, device.public_id),
      "me" => Wire.Ava.json(scope.ava),
      "tekoa" => tekoa(scope.tekoa)
    }
  end

  @doc """
  O retrato do armazenamento: os bytes, a cota, a quebra por tipo, as contagens
  e o lixo.
  """
  @spec storage(storage_stats(), counts_by_kind(), non_neg_integer(), non_neg_integer(), trash_stats()) :: json_object()
  def storage(%{used_bytes: used, quota_bytes: quota} = stats, by_kind, files, photos, trash) do
    %{
      "used_bytes" => used,
      "quota_bytes" => quota,
      "disk_total_bytes" => Map.get(stats, :disk_total_bytes),
      "disk_free_bytes" => Map.get(stats, :disk_free_bytes),
      "by_kind" => by_kind_json(by_kind),
      "files" => files,
      "photos" => photos,
      "trash" => %{"count" => trash.count, "bytes" => trash.bytes}
    }
  end

  @doc "A Tekoa no fio."
  @spec tekoa(tekoa()) :: json_object()
  def tekoa(%Tekoa{} = tekoa) do
    %{
      "public_id" => tekoa.public_id,
      "name" => tekoa.name,
      "domain" => tekoa.domain,
      "storage_quota_bytes" => tekoa.storage_quota_bytes,
      "storage_used_bytes" => tekoa.storage_used_bytes,
      "created_at" => Wire.at(tekoa.inserted_at)
    }
  end

  defp ava_json(%Ava{} = ava), do: Wire.Ava.json(ava)
  defp ava_json(_not_loaded), do: nil

  defp backup_json(%{state: state, at: at, bytes: bytes}) do
    %{"status" => Atom.to_string(state), "at" => Wire.at(at), "bytes" => bytes}
  end

  defp by_kind_json(%{photos: photos, videos: videos, documents: documents, others: others}) do
    %{"photos" => photos, "videos" => videos, "documents" => documents, "others" => others}
  end

  defp device_json(nil), do: nil
  defp device_json(%DeviceToken{} = device), do: device(device, device.public_id)

  defp dimension(value) when is_integer(value), do: value
  defp dimension(_other), do: nil

  # A pasta pai resolvida pela regra de leitura (a mesma que autoriza a
  # leitura do arquivo): null quando ele esta solto na raiz, quando a pasta
  # ja foi para a lixeira ou quando a casa dela nao e legivel.
  defp folder_rkey(scope, file) do
    case Ybira.file_folder_rkey(scope, file) do
      {:ok, folder_rkey} -> folder_rkey
      _error -> nil
    end
  end

  # O fio guarda a data do EXIF sem fuso (ISO8601 cru do worker); com fuso
  # tambem passa, normalizado para UTC.
  defp parse_datetime(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} ->
        {:ok, dt}

      _ ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, ndt} -> {:ok, DateTime.from_naive!(ndt, "Etc/UTC")}
          _error -> :error
        end
    end
  end

  # O estado da rendition, do dono dela no produto (`RenditionStatus`, a
  # mesma leitura que o endpoint de miniatura usa).
  defp rendition(scope, file), do: scope |> RenditionStatus.status(file) |> to_string()

  # A data de captura (EXIF) em UTC com `Z`, segundo truncado. Sem data, ou
  # com data que nao parseia, null (parse leniente, nunca levanta).
  defp taken_at(nil), do: nil
  defp taken_at(%DateTime{} = dt), do: wire_at(dt)
  defp taken_at(%NaiveDateTime{} = ndt), do: wire_at(DateTime.from_naive!(ndt, "Etc/UTC"))

  defp taken_at(value) when is_binary(value) do
    case parse_datetime(value) do
      {:ok, dt} -> wire_at(dt)
      :error -> nil
    end
  end

  defp taken_at(_other), do: nil

  defp tekoa_json(nil), do: nil
  defp tekoa_json(%Tekoa{} = tekoa), do: tekoa(tekoa)

  defp version do
    case Application.spec(:taina, :vsn) do
      nil -> nil
      vsn -> to_string(vsn)
    end
  end

  defp wire_at(dt), do: dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
