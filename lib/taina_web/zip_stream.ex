defmodule TainaWeb.ZipStream do
  @moduledoc """
  Escritor ZIP em streaming, sem dependencia externa.

  Usa o metodo STORE (sem compressao) e o flag UTF-8, com CRC-32 e tamanhos
  no cabecalho local. Cada arquivo e lido duas vezes em blocos de 64 KiB:
  uma para calcular o CRC e outra para emitir os bytes. Assim o consumo de
  memoria fica constante e nenhum arquivo temporario e criado.
  """

  import Plug.Conn

  @type conn :: Plug.Conn.t()
  @type entry :: map()
  @type name :: String.t()

  @chunk_size 65_536
  @utf8_flag 0x0800
  @version 20
  @local_header_signature 0x04034B50
  @central_header_signature 0x02014B50
  @end_of_central_directory_signature 0x06054B50

  @doc """
  Emite o ZIP para `emit_fun`, que recebe iodata e devolve `:ok` ou
  `{:error, reason}`.
  """
  @spec stream([entry()], (iodata() -> :ok | {:error, term()})) :: :ok | {:error, term()}
  def stream(entries, emit_fun) when is_function(emit_fun, 1) do
    case run(entries, :ok, &emit(emit_fun, &1, &2)) do
      {:ok, _state} -> :ok
      {:error, reason, _state} -> {:error, reason}
    end
  end

  @doc """
  Envia o ZIP como resposta chunked, com o nome pedido no cabecalho de
  anexo. Devolve a conn atualizada com os chunks ja enviados.
  """
  @spec stream_to_conn(conn(), name(), [entry()]) :: conn()
  def stream_to_conn(conn, archive_name, entries) do
    conn =
      conn
      |> put_resp_header("content-type", "application/zip")
      # stream chunks, so send_download/3 cannot be used here
      # credo:disable-for-next-line Jump.CredoChecks.NoManualContentDisposition
      |> put_resp_header("content-disposition", content_disposition(archive_name))
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, no-store")
      |> send_chunked(200)

    case run(entries, conn, &emit_conn/2) do
      {:ok, conn} -> conn
      {:error, _reason, conn} -> conn
    end
  end

  defp emit_conn(chunk, conn), do: Plug.Conn.chunk(conn, chunk)

  defp emit(emit_fun, chunk, state) do
    case emit_fun.(chunk) do
      :ok -> {:ok, state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp run(entries, emit_state, chunk_fun) do
    case write_entries(entries, {emit_state, 0, []}, chunk_fun) do
      {:ok, {emit_state, offset, central}} ->
        write_central(central, offset, emit_state, chunk_fun)

      {:error, reason, emit_state} ->
        {:error, reason, emit_state}
    end
  end

  defp write_entries([], {emit_state, offset, central}, _chunk_fun) do
    {:ok, {emit_state, offset, central}}
  end

  defp write_entries(
         [%{blob_path: path, archive_path: name, file: file} | rest],
         {emit_state, offset, central},
         chunk_fun
       ) do
    with {:ok, crc, size} <- crc_and_size(path),
         {dos_time, dos_date} = dos_datetime(file),
         header = local_header(crc, size, dos_time, dos_date, name),
         {:ok, emit_state} <- chunk_fun.(header, emit_state),
         {:ok, emit_state} <- emit_file(path, emit_state, chunk_fun) do
      central_entry = %{
        crc: crc,
        dos_date: dos_date,
        dos_time: dos_time,
        local_offset: offset,
        name: name,
        size: size
      }

      next_offset = offset + IO.iodata_length(header) + size

      write_entries(rest, {emit_state, next_offset, [central_entry | central]}, chunk_fun)
    else
      {:error, reason} -> {:error, reason, emit_state}
      {:error, reason, emit_state} -> {:error, reason, emit_state}
    end
  end

  defp write_central(central, offset, emit_state, chunk_fun) do
    headers = central |> Enum.reverse() |> Enum.map(&central_header/1)
    central_size = IO.iodata_length(headers)
    eocd = end_of_central_directory(length(headers), central_size, offset)

    with {:ok, emit_state} <- chunk_fun.(headers, emit_state),
         {:ok, emit_state} <- chunk_fun.(eocd, emit_state) do
      {:ok, emit_state}
    else
      {:error, reason} -> {:error, reason, emit_state}
    end
  end

  defp crc_and_size(path) do
    # O caminho vem resolvido pelo servidor a partir do blob do arquivo.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.open(path, [:read, :binary], &crc_and_size_io/1) do
      {:ok, {:ok, crc, size}} -> {:ok, crc, size}
      {:ok, {:error, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp crc_and_size_io(io, crc \\ 0, size \\ 0) do
    case IO.binread(io, @chunk_size) do
      :eof ->
        {:ok, crc, size}

      chunk when is_binary(chunk) ->
        crc_and_size_io(io, :erlang.crc32(crc, chunk), size + byte_size(chunk))

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp emit_file(path, emit_state, chunk_fun) do
    # O caminho vem resolvido pelo servidor a partir do blob do arquivo.
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    case File.open(path, [:read, :binary], fn io -> emit_file_chunks(io, emit_state, chunk_fun) end) do
      {:ok, {:ok, emit_state}} -> {:ok, emit_state}
      {:ok, {:error, reason, emit_state}} -> {:error, reason, emit_state}
      {:error, reason} -> {:error, reason, emit_state}
    end
  end

  defp emit_file_chunks(io, emit_state, chunk_fun) do
    case IO.binread(io, @chunk_size) do
      :eof ->
        {:ok, emit_state}

      chunk when is_binary(chunk) ->
        case chunk_fun.(chunk, emit_state) do
          {:ok, emit_state} -> emit_file_chunks(io, emit_state, chunk_fun)
          {:error, reason} -> {:error, reason, emit_state}
        end

      {:error, reason} ->
        {:error, reason, emit_state}
    end
  end

  defp local_header(crc, size, dos_time, dos_date, name) do
    [
      <<@local_header_signature::little-32>>,
      <<@version::little-16, @utf8_flag::little-16, 0::little-16>>,
      <<dos_time::little-16, dos_date::little-16>>,
      <<crc::little-32, size::little-32, size::little-32>>,
      <<byte_size(name)::little-16, 0::little-16>>,
      name
    ]
  end

  defp central_header(entry) do
    [
      <<@central_header_signature::little-32>>,
      <<@version::little-16, @version::little-16>>,
      <<@utf8_flag::little-16, 0::little-16>>,
      <<entry.dos_time::little-16, entry.dos_date::little-16>>,
      <<entry.crc::little-32, entry.size::little-32, entry.size::little-32>>,
      <<byte_size(entry.name)::little-16, 0::little-16, 0::little-16>>,
      <<0::little-16, 0::little-16>>,
      <<0::little-32>>,
      <<entry.local_offset::little-32>>,
      entry.name
    ]
  end

  defp end_of_central_directory(count, central_size, central_offset) do
    <<@end_of_central_directory_signature::little-32, 0::little-16, 0::little-16, count::little-16, count::little-16,
      central_size::little-32, central_offset::little-32, 0::little-16>>
  end

  defp dos_datetime(%{updated_at: %DateTime{} = at}) do
    if at.year in 1980..2107 do
      {
        at.hour * 2048 + at.minute * 32 + div(at.second, 2),
        (at.year - 1980) * 512 + at.month * 32 + at.day
      }
    else
      fallback_dos_datetime()
    end
  end

  defp dos_datetime(_file), do: fallback_dos_datetime()

  defp fallback_dos_datetime, do: {0, 33}

  defp content_disposition(name) do
    ascii = String.replace(name, ~r/[^\x20-\x7E]|["\\]/, "_")
    encoded = URI.encode(name, &URI.char_unreserved?/1)
    ~s(attachment; filename="#{ascii}"; filename*=UTF-8''#{encoded})
  end
end
