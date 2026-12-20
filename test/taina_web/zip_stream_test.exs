defmodule TainaWeb.ZipStreamTest do
  use ExUnit.Case, async: true

  alias TainaWeb.ZipStream
  alias Ypy.Ybira.File, as: YbiraFile

  setup do
    dir = Path.join(System.tmp_dir!(), "taina_zip_stream_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  test "writes a single file that extracts with the same name and bytes", %{dir: dir} do
    entry = entry(dir, "arquivo.txt", "arquivo.txt", "conteudo do arquivo")

    assert {:ok, %{"arquivo.txt" => "conteudo do arquivo"}} = extract([entry])
  end

  test "keeps nested paths, UTF-8 names and zero-byte files", %{dir: dir} do
    entries = [
      entry(dir, "relatório.txt", "relatório.txt", "texto com acento"),
      entry(dir, "Atas/2026/vazia.txt", "vazia.txt", ""),
      entry(dir, "Atas/nota.txt", "nota.txt", "nota")
    ]

    assert {:ok, files} = extract(entries)

    assert files == %{
             "relatório.txt" => "texto com acento",
             "Atas/2026/vazia.txt" => "",
             "Atas/nota.txt" => "nota"
           }
  end

  test "streams files larger than one chunk without losing bytes", %{dir: dir} do
    contents = :binary.copy("0123456789abcdef", 10_000)
    entry = entry(dir, "grande.bin", "grande.bin", contents)

    assert {:ok, %{"grande.bin" => extracted}} = extract([entry])
    assert extracted == contents
  end

  test "stops and returns the emit error", %{dir: dir} do
    entry = entry(dir, "arquivo.txt", "arquivo.txt", "conteudo")

    assert {:error, :closed} = ZipStream.stream([entry], fn _chunk -> {:error, :closed} end)
  end

  defp entry(dir, archive_path, filename, contents) do
    path = Path.join(dir, filename)
    File.mkdir_p!(Path.dirname(path))
    # credo:disable-for-next-line OeditusCredo.Check.Security.PathTraversal
    File.write!(path, contents)

    %{
      archive_path: archive_path,
      blob_path: path,
      file: %YbiraFile{
        nome: filename,
        tamanho: byte_size(contents),
        updated_at: DateTime.utc_now()
      }
    }
  end

  defp extract(entries) do
    zip = zip_binary(entries)

    case :zip.extract(zip, [:memory]) do
      {:ok, files} ->
        {:ok, Map.new(files, fn {name, contents} -> {List.to_string(name), contents} end)}

      error ->
        error
    end
  end

  defp zip_binary(entries) do
    {:ok, collector} = Agent.start_link(fn -> [] end)

    :ok =
      ZipStream.stream(entries, fn chunk ->
        Agent.update(collector, &[chunk | &1])
        :ok
      end)

    chunks = Agent.get(collector, &Enum.reverse/1)
    Agent.stop(collector)
    IO.iodata_to_binary(chunks)
  end
end
