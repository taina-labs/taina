defmodule Taina.Maraca.Events do
  @moduledoc "The local Maraca event ledger and its read projections."

  import Ecto.Query

  alias Taina.Keys
  alias Taina.Repo
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Tekoa
  alias Ypy.Mural.Entry
  alias Ypy.Mural.Store, as: MuralStore

  require Logger

  @event_page_limit 50
  @public_event_types ~W(
    backup_failed backup_scheduled backup_succeeded invite_accepted
    member_deactivated member_reactivated mudar_papel publicar quota_changed
    tirar_da_praca
  )

  @doc """
  A projecao legivel do mural: as entradas da cadeia, da mais recente para a
  mais antiga, com paginacao por offset. O `payload` de cada entrada traz o
  que a frase precisa (o ator vem em `"actor"`).
  """
  def list_events(%Ypy.Scope{} = scope, opts \\ []) do
    limit = Keyword.get(opts, :limit, @event_page_limit)
    offset = Keyword.get(opts, :offset, 0)

    Repo.with_scope(scope, fn ->
      query =
        from(e in Entry,
          where: e.tekoa_id == ^scope.tekoa.id,
          where: e.tipo in ^@public_event_types,
          order_by: [desc: e.seq]
        )

      rows =
        query
        |> limit(^(limit + 1))
        |> offset(^offset)
        # Actor names are resolved in one batch by the caller.
        # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingPreload
        |> Repo.all()

      if length(rows) > limit do
        {:ok, %{events: Enum.take(rows, limit), next_offset: offset + limit}}
      else
        {:ok, %{events: rows, next_offset: nil}}
      end
    end)
  end

  @doc "O evento mais recente de backup concluido ou falhado no mural da comunidade."
  def latest_backup_event(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      entry =
        Repo.one(
          from(e in Entry,
            where: e.tekoa_id == ^scope.tekoa.id,
            where: e.tipo in ["backup_succeeded", "backup_failed"],
            order_by: [desc: e.seq],
            limit: 1
          )
        )

      {:ok, entry}
    end)
  end

  @doc "Resolve os nomes sociais dos atores presentes em uma pagina do mural."
  def mural_actor_names(%Ypy.Scope{} = scope, public_ids) when is_list(public_ids) do
    ids = public_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    Repo.with_scope(scope, fn ->
      pairs =
        Repo.all(
          from(a in Ava,
            where: a.tekoa_id == ^scope.tekoa.id and a.public_id in ^ids,
            select: {a.public_id, {a.display_name, a.username}}
          )
        )

      {:ok, Map.new(pairs, fn {pid, {display_name, username}} -> {pid, display_name || username} end)}
    end)
  end

  def subscribe_to_my_events(%Ava{public_id: pid}) do
    Phoenix.PubSub.subscribe(Taina.PubSub, "maraca:ava:" <> pid)
  end

  @doc "Registra um ato do sistema sem atribuir um morador como ator."
  def record_system_event(type, %{} = payload) do
    case system_tekoa() do
      {:ok, %Tekoa{} = tekoa} ->
        append_system_event(tekoa, type, payload)

      {:error, reason} ->
        Logger.warning(
          "Mural: nao foi possivel resolver a comunidade para #{inspect(type)}",
          reason: inspect(reason)
        )

        :ok
    end
  rescue
    error in [Ecto.QueryError, DBConnection.ConnectionError, Exqlite.Error] ->
      Logger.warning(
        "Mural: excecao ao registrar evento do sistema, #{inspect(type)}",
        reason: inspect(error)
      )

      :ok
  end

  defp system_tekoa do
    Repo.with_system(fn ->
      case Repo.one(Tekoa, skip_tekoa_id: true) do
        %Tekoa{} = tekoa -> {:ok, tekoa}
        nil -> {:error, :not_bootstrapped}
      end
    end)
  end

  defp append_system_event(tekoa, type, payload) do
    result =
      Repo.with_tekoa(tekoa.public_id, fn ->
        MuralStore.append(Repo, Keys.new(), tekoa.id, to_string(type), payload)
      end)

    case result do
      {:ok, _entry} ->
        :telemetry.execute([:taina, :maraca, :event], %{count: 1}, %{type: type})
        :ok

      {:error, reason} ->
        Logger.warning(
          "Mural: falha ao registrar evento do sistema, #{inspect(type)}",
          reason: inspect(reason)
        )

        :ok
    end
  end

  @doc """
  Registra um ato do produto na cadeia da Tekoa. Falhas de gravacao sao registradas
  em log e nao desfazem o ato que ja aconteceu.
  """
  def record_event(%Ypy.Scope{} = scope, type, %{} = payload) do
    result = append_event(scope, type, payload)

    case result do
      {:ok, _entry} ->
        # Camada 3 da transparencia (RFC_003 secao 6): metrica na caixa, sem
        # reporter para fora. O tipo no metadata, nunca ids de tekoa/ava.
        :telemetry.execute([:taina, :maraca, :event], %{count: 1}, %{type: type})
        :ok

      {:error, reason} ->
        Logger.warning("Mural: falha ao registrar evento (o ato ja aconteceu), #{inspect(type)}",
          reason: inspect(reason)
        )

        :ok
    end
  rescue
    error in [Ecto.QueryError, DBConnection.ConnectionError, Exqlite.Error] ->
      Logger.warning("Mural: excecao ao registrar evento (o ato ja aconteceu), #{inspect(type)}",
        reason: inspect(error)
      )

      :ok
  end

  defp append_event(%Ypy.Scope{tekoa: %{id: tekoa_id}} = scope, type, payload) when is_integer(tekoa_id) do
    Repo.with_scope(scope, fn ->
      MuralStore.append(
        Repo,
        Keys.new(),
        tekoa_id,
        to_string(type),
        Map.put(payload, "actor", scope.ava.public_id)
      )
    end)
  end

  defp append_event(%Ypy.Scope{tekoa: %{id: tekoa_id}}, _type, _payload) do
    {:error, {:invalid_tekoa_id, tekoa_id}}
  end
end
