defmodule Taina.Maraca.Invites do
  @moduledoc "Invitation creation, acceptance, status, and revocation."

  import Ecto.Query

  alias Taina.Maraca.Convite
  alias Taina.Maraca.Events
  alias Taina.Maraca.Members
  alias Taina.Repo
  alias Taina.Scope
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Policy
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId

  @doc """
  O aceite do convite: username, display_name e senha; a conta ativa. Token
  expirado ou conta desativada recusam. O papel
  vai no registro do mural para o aceite de zelador ser legivel na cadeia.
  """
  def accept_invite(token, attrs) do
    with %Ava{} = ava <- find_by_token(:invite_token_hash, token),
         false <- Policy.invite_expired?(ava.invite_sent_at, DateTime.utc_now()),
         nil <- ava.deactivated_at do
      result =
        Repo.with_tekoa(tekoa_public_id(ava), fn -> aceitar_convite(ava, attrs) end)

      with {:ok, %{ava: accepted, tekoa: tekoa}} <- result do
        Events.record_event(Scope.new(accepted, tekoa), :invite_accepted, %{
          "role" => Atom.to_string(accepted.papel)
        })

        {:ok, accepted}
      end
    else
      nil -> accept_convite_invite(token, attrs)
      _ -> {:error, :invalid_token}
    end
  end

  @doc "Um convite pendente cujo token ja passou da validade."
  def invite_expired?(%Ava{} = ava) do
    Policy.invite_expired?(ava.invite_sent_at, DateTime.utc_now())
  end

  @doc """
  Status de um convite pelo token cru, sem consumir nada: `:ok` quando o link
  ainda vale (conta pendente, nao expirada, nao desativada); `:invalid` caso
  contrario. Espelha as condicoes de `accept_invite/2` para a tela de aceite
  mostrar o beco sem saida antes de a pessoa preencher o formulario inteiro.
  """
  def invite_status(token) do
    case find_by_token(:invite_token_hash, token) do
      %Ava{deactivated_at: nil} = ava ->
        if Policy.invite_expired?(ava.invite_sent_at, DateTime.utc_now()), do: :invalid, else: :ok

      %Ava{} ->
        :invalid

      nil ->
        convite_status(token)
    end
  end

  @doc """
  O convite (fluxo do produto): um Ava pendente com token hasheado; o token
  cru volta pro chamador montar o link/QR. O registro do mural vai para a
  cadeia depois do commit: a escrita do ledger e consequencia, e nao pode
  derrubar o convite.
  """
  def invite_user(%Ava{} = zelador, %Tekoa{} = tekoa, opts \\ []) do
    if Members.zelador?(zelador) and zelador.tekoa_id == tekoa.id do
      raw_token = generate_token()

      attrs = %{
        tekoa_id: tekoa.id,
        invited_by_id: zelador.id,
        papel: Keyword.get(opts, :role, :morador),
        invite_token_hash: hash_token(raw_token),
        invite_sent_at: agora(),
        invited_at: agora()
      }

      result =
        Repo.with_tekoa(tekoa.public_id, fn ->
          Repo.insert(Ava.invitation_changeset(%Ava{}, attrs))
        end)

      with {:ok, ava} <- result do
        Events.record_event(Scope.new(zelador, tekoa), :invite_created, %{
          "role" => Atom.to_string(attrs.papel)
        })

        {:ok, %{ava: ava, token: raw_token}}
      end
    else
      {:error, :not_zelador}
    end
  end

  @doc """
  O convite coletivo (multiuso): um token hasheado com um teto de usos. O
  token cru volta pro chamador montar o link/QR. O registro do mural vai para
  a cadeia depois do commit: a escrita do ledger e consequencia, e nao pode
  derrubar o convite.
  """
  def create_group_invite(%Ava{} = zelador, %Tekoa{} = tekoa, opts \\ []) do
    if Members.zelador?(zelador) and zelador.tekoa_id == tekoa.id do
      do_create_group_invite(zelador, tekoa, opts)
    else
      {:error, :not_zelador}
    end
  end

  @doc "Os convites coletivos nao revogados da Tekoa, do mais recente para o mais antigo."
  def list_group_invites(%Ypy.Scope{} = scope) do
    with :ok <- ensure_zelador(scope) do
      Repo.with_scope_read(scope, fn ->
        query =
          from(c in Convite,
            where: c.tekoa_id == ^scope.tekoa.id and is_nil(c.revoked_at),
            order_by: [desc: c.inserted_at, desc: c.id]
          )

        {:ok, Repo.all(query)}
      end)
    end
  end

  @doc "Revoga um convite coletivo. Revogar de novo devolve o mesmo convite, sem novo evento."
  def revoke_group_invite(%Ypy.Scope{} = scope, convite_public_id) do
    with :ok <- ensure_zelador(scope) do
      result = Repo.with_scope(scope, fn -> do_revoke_group_invite(scope, convite_public_id) end)

      case result do
        {:ok, {:revoked, convite}} ->
          Events.record_event(scope, :invite_revoked, %{
            "max_uses" => convite.max_uses,
            "role" => "morador"
          })

          {:ok, convite}

        {:ok, {:already_revoked, convite}} ->
          {:ok, convite}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # O attrs cru entra no changeset do kernel: o cast (nome, display e
  # senha) e a whitelist, e aceita chaves de string ou atomo.
  defp aceitar_convite(ava, attrs) do
    with {:ok, accepted} <- Repo.update(Ava.accept_changeset(ava, attrs)) do
      {:ok, %{ava: accepted, tekoa: Repo.get!(Tekoa, accepted.tekoa_id)}}
    end
  end

  defp accept_convite_invite(token, attrs) do
    case find_convite_by_token(token) do
      %Convite{} = convite ->
        if Convite.active?(convite, DateTime.utc_now()) do
          accept_active_convite(convite, attrs)
        else
          {:error, :invalid_token}
        end

      nil ->
        {:error, :invalid_token}
    end
  end

  defp accept_active_convite(convite, attrs) do
    result =
      Repo.with_tekoa(tekoa_public_id_by_id(convite.tekoa_id), fn ->
        aceitar_convite_coletivo(convite, attrs)
      end)

    with {:ok, %{ava: accepted, tekoa: tekoa}} <- result do
      Events.record_event(Scope.new(accepted, tekoa), :invite_accepted, %{
        "role" => Atom.to_string(accepted.papel)
      })

      {:ok, accepted}
    end
  end

  defp aceitar_convite_coletivo(convite, attrs) do
    now = agora()

    {updated, _rows} =
      Repo.update_all(
        from(c in Convite,
          where:
            c.id == ^convite.id and c.tekoa_id == ^convite.tekoa_id and
              is_nil(c.revoked_at) and c.expires_at > ^now and
              c.uses_count < c.max_uses
        ),
        inc: [uses_count: 1],
        set: [updated_at: now]
      )

    case updated do
      1 -> insert_accepted_ava(convite, attrs, now)
      _other -> {:error, :invalid_token}
    end
  end

  defp insert_accepted_ava(convite, attrs, now) do
    changeset =
      %Ava{
        invited_at: now,
        invited_by_id: convite.invited_by_id,
        papel: :morador,
        tekoa_id: convite.tekoa_id
      }
      |> Ava.accept_changeset(attrs)
      |> Ecto.Changeset.validate_length(:display_name, max: 80)

    case Repo.insert(changeset) do
      {:ok, accepted} -> {:ok, %{ava: accepted, tekoa: Repo.get!(Tekoa, accepted.tekoa_id)}}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp convite_status(token) do
    case find_convite_by_token(token) do
      %Convite{} = convite ->
        if Convite.active?(convite, DateTime.utc_now()), do: :ok, else: :invalid

      nil ->
        :invalid
    end
  end

  defp do_create_group_invite(zelador, tekoa, opts) do
    raw_token = generate_token()
    now = agora()
    expires_at = DateTime.shift(now, second: Policy.invite_max_age_seconds())

    convite = %Convite{
      expires_at: expires_at,
      invited_by_id: zelador.id,
      papel: :morador,
      tekoa_id: tekoa.id,
      token_hash: hash_token(raw_token)
    }

    changeset =
      Convite.creation_changeset(convite, %{
        label: Keyword.get(opts, :label),
        max_uses: Keyword.get(opts, :max_uses, Convite.default_max_uses())
      })

    case Repo.with_tekoa(tekoa.public_id, fn -> Repo.insert(changeset) end) do
      {:ok, convite} ->
        Events.record_event(Scope.new(zelador, tekoa), :invite_created, %{
          "max_uses" => convite.max_uses,
          "role" => "morador"
        })

        {:ok, %{convite: convite, token: raw_token}}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp do_revoke_group_invite(scope, convite_public_id) do
    with true <- PublicId.valid?(convite_public_id),
         %Convite{} = convite <-
           Repo.get_by(Convite, public_id: convite_public_id, tekoa_id: scope.tekoa.id) do
      revoke_existing_convite(convite)
    else
      _other -> {:error, :not_found}
    end
  end

  defp revoke_existing_convite(%Convite{revoked_at: %DateTime{}} = convite), do: {:ok, {:already_revoked, convite}}

  defp revoke_existing_convite(%Convite{} = convite) do
    convite
    |> Ecto.Changeset.change(revoked_at: agora())
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:ok, {:revoked, updated}}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp find_convite_by_token(token) when is_binary(token) do
    # A database failure must not be reported as an invalid invitation link.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, convite} =
      Repo.with_system_read(fn ->
        {:ok, Repo.get_by(Convite, [token_hash: hash_token(token)], skip_tekoa_id: true)}
      end)

    convite
  end

  defp find_convite_by_token(_token), do: nil

  defp tekoa_public_id_by_id(tekoa_id) do
    # The Tekoa is required to open its tenant context; a lookup failure must surface.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, public_id} =
      Repo.with_system_read(fn ->
        {:ok, Repo.get!(Tekoa, tekoa_id, skip_tekoa_id: true).public_id}
      end)

    public_id
  end

  defp do_revoke_invite(scope, public_id) do
    with {:ok, member} <- fetch_member(scope, public_id),
         :ok <- ensure_pending_invite(member) do
      # O convite pendente nao tem identidade nem dados (nada aponta para ele),
      # entao revogar apaga a linha. Um soft-delete deixaria um morador sem
      # nome na lista para sempre.
      Repo.delete(member)
    end
  end

  # So convite ainda nao aceito e revogavel. Conta ja ativada se remove com
  # desativar (soft): apagar a linha levaria as concessoes e os pedidos junto
  # e sumiria com o historico.
  defp ensure_pending_invite(%Ava{activated_at: nil}), do: :ok

  defp ensure_pending_invite(%Ava{}), do: {:error, :not_pending}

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

  defp find_by_token(hash_field, token) when is_binary(token) do
    # Consulta de sistema: usada no aceite/reset, antes de haver contexto --
    # a busca e justamente o que constroi o contexto.
    # A database failure must not be reported as an invalid invitation or reset link.
    # credo:disable-for-next-line OeditusCredo.Check.Warning.MissingErrorHandling
    {:ok, ava} =
      Repo.with_system(fn ->
        {:ok, Repo.get_by(Ava, [{hash_field, hash_token(token)}], skip_tekoa_id: true)}
      end)

    ava
  end

  defp find_by_token(_hash_field, _token), do: nil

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

  defp generate_token, do: Nanoid.generate(32)

  # Hash SHA256 do token cru, o mesmo formato consultado por find_by_token/2.
  defp hash_token(raw_token) do
    :sha256 |> :crypto.hash(raw_token) |> Base.encode64(padding: false)
  end

  defp agora, do: DateTime.truncate(DateTime.utc_now(), :second)

  def revoke_invite(%Ypy.Scope{} = scope, member_public_id) do
    with :ok <- ensure_zelador(scope) do
      result = Repo.with_scope(scope, fn -> do_revoke_invite(scope, member_public_id) end)

      with {:ok, member} <- result do
        Events.record_event(scope, :invite_revoked, %{"role" => Atom.to_string(member.papel)})
      end

      result
    end
  end

  defp ensure_zelador(%Ypy.Scope{ava: ava}) do
    if Members.zelador?(ava), do: :ok, else: {:error, :unauthorized}
  end
end
