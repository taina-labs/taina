defmodule TainaWeb.Quota do
  @moduledoc false

  use Gettext, backend: TainaWeb.Gettext

  @gigabyte 1024 * 1024 * 1024

  def gigabyte, do: @gigabyte

  def bytes_to_gb(bytes) when is_integer(bytes), do: div(bytes, @gigabyte)

  def gb_to_bytes(gb) when is_binary(gb) do
    case Integer.parse(gb) do
      {n, ""} when n > 0 -> {:ok, n * @gigabyte}
      _other -> {:error, quota_invalid_message()}
    end
  end

  def gb_to_bytes(_other), do: {:error, quota_invalid_message()}

  def parse_quota(%{"storage_quota" => "inteiro"} = _params, _disk_size), do: {:ok, nil}

  def parse_quota(%{"storage_quota" => "limite", "quota_gb" => gb} = _params, disk_size) do
    with {:ok, bytes} <- gb_to_bytes(gb),
         :ok <- within_disk?(bytes, disk_size) do
      {:ok, bytes}
    end
  end

  def parse_quota(_params, _disk_size) do
    {:error, gettext("Escolha o limite: o disco inteiro ou um número de GB.")}
  end

  def validate_quota(%{"storage_quota" => "limite"} = data, disk_size) do
    case gb_to_bytes(data["quota_gb"] || "") do
      {:ok, bytes} ->
        case within_disk?(bytes, disk_size) do
          :ok -> %{}
          {:error, message} -> %{"quota_gb" => message}
        end

      {:error, message} ->
        %{"quota_gb" => message}
    end
  end

  def validate_quota(_data, _disk_size), do: %{}

  defp quota_invalid_message do
    gettext("O limite precisa ser um número de GB maior que zero.")
  end

  defp within_disk?(_bytes, nil), do: :ok
  defp within_disk?(bytes, disk_size) when bytes <= disk_size, do: :ok

  defp within_disk?(_bytes, disk_size) do
    {:error, gettext("O disco tem %{gb} GB. Escolha um limite menor.", gb: bytes_to_gb(disk_size))}
  end
end
