defmodule Taina.Maraca.Devices do
  @moduledoc "Device token creation, authentication, listing, and revocation."

  import Ecto.Query

  alias Taina.Maraca.DeviceToken
  alias Taina.Maraca.Members
  alias Taina.Repo
  alias Taina.Scope
  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId

  require Logger

  @device_last_used_window_seconds 5 * 60

  # Callers derive this scope from login, invitation acceptance, or password reset.
  # The token is always bound to that authenticated account and its Tekoa.
  # credo:disable-for-next-line OeditusCredo.Check.Security.MissingAuthorization
  @doc """
  Cria um token de dispositivo para quem esta agindo: o irmao mobile da sessao
  Phoenix. O segredo cru (`tnd_` mais 32 caracteres) volta uma unica vez, para
  o cliente guardar; no banco fica so o hash. Sem evento no mural: entrar no
  proprio celular e higiene de conta, como trocar a senha.
  """
  def create_device_token(%Ypy.Scope{} = scope, name) do
    raw_token = "tnd_" <> generate_token()

    device =
      %DeviceToken{}
      |> DeviceToken.changeset(%{name: name})
      |> Ecto.Changeset.change(%{
        token_hash: hash_token(raw_token),
        ava_id: scope.ava.id,
        tekoa_id: scope.tekoa.id
      })

    Repo.with_scope(scope, fn ->
      case Repo.insert(device) do
        {:ok, device} -> {:ok, %{device: device, token: raw_token}}
        {:error, changeset} -> {:error, changeset}
      end
    end)
  end

  @doc """
  Os dispositivos de quem esta agindo, do mais recente para o mais antigo. A
  listagem e da propria pessoa: a zeladora revoga o dispositivo de outra, mas
  nao ve a lista dela.
  """
  def list_devices(%Ypy.Scope{} = scope) do
    Repo.with_scope(scope, fn ->
      devices =
        from(d in DeviceToken,
          where: d.tekoa_id == ^scope.tekoa.id and d.ava_id == ^scope.ava.id,
          order_by: [desc: d.inserted_at, desc: d.id]
        )

      {:ok, Repo.all(devices)}
    end)
  end

  defp active_device(%DeviceToken{revoked_at: nil, ava: %Ava{} = ava} = device) do
    if ava.activated_at != nil and ava.deactivated_at == nil do
      {:ok, device}
    else
      :error
    end
  end

  defp active_device(_device), do: :error

  defp load_device(token_hash) do
    # System lookup: load the account and Tekoa explicitly because preloads
    # cannot use skip_tekoa_id.
    case Repo.get_by(DeviceToken, [token_hash: token_hash], skip_tekoa_id: true) do
      nil ->
        nil

      device ->
        ava = Repo.get(Ava, device.ava_id, skip_tekoa_id: true)
        tekoa = Repo.get(Tekoa, device.tekoa_id, skip_tekoa_id: true)
        %{device | ava: ava, tekoa: tekoa}
    end
  end

  defp maybe_touch_last_used(%DeviceToken{last_used_at: at} = device) do
    if stale_usage?(at), do: stamp_usage(device), else: device
  end

  defp revoke(%DeviceToken{revoked_at: %DateTime{}} = device), do: {:ok, device}

  defp revoke(%DeviceToken{} = device) do
    device
    |> Ecto.Changeset.change(revoked_at: agora())
    |> Repo.update()
  end

  defp generate_token, do: Nanoid.generate(32)

  # Hash SHA256 do token cru, o mesmo formato consultado por find_by_token/2.
  defp hash_token(raw_token) do
    :sha256 |> :crypto.hash(raw_token) |> Base.encode64(padding: false)
  end

  defp agora, do: DateTime.truncate(DateTime.utc_now(), :second)

  defp revoke_allowed(%Ypy.Scope{} = scope, %DeviceToken{ava_id: ava_id} = device) do
    if ava_id == scope.ava.id or Members.zelador?(scope.ava) do
      revoke(device)
    else
      {:error, :unauthorized}
    end
  end

  defp revoke_known_device(%Ypy.Scope{} = scope, device_public_id) do
    Repo.with_scope(scope, fn ->
      case Repo.get_by(DeviceToken, public_id: device_public_id, tekoa_id: scope.tekoa.id) do
        nil -> {:error, :not_found}
        %DeviceToken{} = device -> revoke_allowed(scope, device)
      end
    end)
  end

  # O carimbo de uso so vale a pena a cada janela: sem escrita no caminho quente.
  @device_last_used_window_seconds 5 * 60
  defp stale_usage?(nil), do: true

  defp stale_usage?(%DateTime{} = at) do
    DateTime.diff(agora(), at) >= @device_last_used_window_seconds
  end

  # O carimbo e auxiliar: se a escrita falhar, a autenticacao segue com o
  # dispositivo ja lido, em vez de derrubar uma requisicao valida.
  defp stamp_usage(%DeviceToken{} = device) do
    result =
      Repo.with_tekoa(device.tekoa.public_id, fn ->
        device
        |> Ecto.Changeset.change(last_used_at: agora())
        |> Repo.update()
      end)

    case result do
      {:ok, updated} -> updated
      {:error, _changeset} -> device
    end
  end

  @doc """
  Trocou a senha, derrubou os aparelhos: revoga os tokens de dispositivo de
  quem esta agindo, menos o da chamada (`except:`) -- web e shell nao tem
  aparelho de chamada, entao chamam com `except: nil`, que derruba todos.
  Best-effort, como o logout: um aparelho que sumiu da mesa (expurgo, corrida
  concorrente) nao derruba a troca de senha, o token dele ja nao vale nada.
  """
  def revoke_other_devices(%Ypy.Scope{} = scope, opts \\ []) do
    except = Keyword.get(opts, :except)

    case list_devices(scope) do
      {:ok, devices} ->
        devices
        |> Enum.reject(&(&1.public_id == except))
        |> Enum.each(fn device -> _ = revoke_device(scope, device.public_id) end)

        :ok

      {:error, reason} ->
        Logger.warning("Maraca: falha ao revogar aparelhos", reason: inspect(reason))
        :ok
    end
  end

  @doc """
  Revoga um dispositivo pela propria pessoa ou pela zeladora. A operacao e
  idempotente e uma revogacao repetida devolve o mesmo dispositivo.
  """
  def revoke_device(%Ypy.Scope{} = scope, device_public_id) do
    if PublicId.valid?(device_public_id) do
      revoke_known_device(scope, device_public_id)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Resolve o segredo cru de um dispositivo no contexto da requisicao. A conta e
  revalidada em cada chamada, entao uma conta desativada nao resolve o token.
  """
  def resolve_device_token(token) when is_binary(token) do
    token_hash = hash_token(token)

    with {:ok, device} <- Repo.with_system(fn -> {:ok, load_device(token_hash)} end) do
      case active_device(device) do
        {:ok, device} ->
          device = maybe_touch_last_used(device)
          {:ok, %{scope: Scope.new(device.ava, device.tekoa), device: device}}

        :error ->
          {:error, :not_authenticated}
      end
    end
  end

  def resolve_device_token(_token), do: {:error, :not_authenticated}
end
