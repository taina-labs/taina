defmodule Taina.YbiraTest do
  use Taina.DataCase, async: true

  import Ecto.Query
  import Taina.Fixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Taina.Maraca
  alias Taina.Scope
  alias Taina.Ybira
  alias Taina.Ybira.BlobLock
  alias Taina.Ybira.Workers.Rendition
  alias Ypy.BlobStore.Disk
  alias Ypy.Cid
  alias Ypy.Maraca.Tekoa
  alias Ypy.Mural.Store
  alias Ypy.Ybira.File, as: YbiraFile
  alias Ypy.Ybira.Folder

  describe "upload/3" do
    test "stores the file on disk, inserts the record and updates usage" do
      scope = scope_fixture()
      upload_path = tmp_upload_fixture("olá ybira", "ferias.txt")

      assert {:ok, file} = Ybira.upload(scope, upload_path, filename: "minhas_ferias.txt")

      assert file.nome == "minhas_ferias.txt"
      assert file.mime == "text/plain"
      assert file.tamanho == byte_size("olá ybira")
      assert String.length(file.rkey) == 13
      assert file.hash == :sha256 |> :crypto.hash("olá ybira") |> Base.encode16(case: :lower)

      # Os bytes ficam no BlobStore, endereçados pelo CID (layout blobs/).
      assert {:ok, path} = Ybira.blob_path(file)
      assert File.exists?(path)

      tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
      assert tekoa.storage_used_bytes == file.tamanho
    end

    test "rejects upload beyond the tekoa quota" do
      tekoa = tekoa_fixture(%{storage_quota_bytes: 4})
      scope = tekoa |> ava_fixture() |> Scope.new(tekoa)
      upload_path = tmp_upload_fixture("mais que quatro bytes")

      assert {:error, :storage_quota_exceeded} = Ybira.upload(scope, upload_path)

      tekoa = Repo.get!(Tekoa, tekoa.id, skip_tekoa_id: true)
      assert tekoa.storage_used_bytes == 0
    end

    test "returns error for a missing temporary file" do
      scope = scope_fixture()

      assert {:error, :enoent} = Ybira.upload(scope, "/tmp/nao_existe_#{System.unique_integer()}")
    end
  end

  describe "upload_with_success/4" do
    test "callback writes roll back with the file, record, Mural and quota" do
      tekoa = tekoa_fixture()
      scope = Scope.new(active_ava_fixture(tekoa), tekoa)
      contents = "callback transaction rollback"
      upload_path = tmp_upload_fixture(contents, "atomic.txt")
      cid = Cid.from_data(contents, Cid.raw())

      Oban.Testing.with_testing_mode(:manual, fn ->
        callback = fn file ->
          assert %YbiraFile{id: id} = file
          assert Repo.get!(YbiraFile, id)

          tekoa = Repo.get!(Tekoa, scope.tekoa.id)
          assert tekoa.storage_used_bytes == byte_size(contents)
          assert {:ok, _tekoa} = Repo.update(Ecto.Changeset.change(tekoa, name: "temporary"))

          assert {:ok, _job} =
                   %{file_id: file.id, tekoa_public_id: scope.tekoa.public_id}
                   |> Rendition.new()
                   |> Oban.insert()

          {:error, :completion_failed}
        end

        assert {:error, :completion_failed} =
                 Ybira.upload_with_success(scope, upload_path, [], callback)

        assert rendition_jobs() == []
      end)

      assert {:ok, %{items: []}} = Ybira.list_files(scope)
      assert {:error, :not_found} = Disk.fetch(Taina.Blobs.new(), cid)

      assert {:ok, result} =
               Repo.with_tekoa(scope.tekoa.public_id, fn ->
                 {:ok,
                  %{
                    files: Repo.aggregate(YbiraFile, :count),
                    records: Repo.aggregate(Ypy.Ybira.Record, :count),
                    used_bytes: Repo.get!(Tekoa, scope.tekoa.id).storage_used_bytes,
                    mural: Store.cadeia(Repo, scope.tekoa.id)
                  }}
               end)

      assert result == %{files: 0, records: 0, used_bytes: 0, mural: []}
      assert Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true).name != "temporary"
    end

    test "async image callback owns the single rendition enqueue" do
      tekoa = tekoa_fixture()
      scope = Scope.new(active_ava_fixture(tekoa), tekoa)
      upload_path = tmp_image_fixture(width: 24, height: 16, filename: "async.jpg")

      Oban.Testing.with_testing_mode(:manual, fn ->
        callback = fn file ->
          assert %YbiraFile{} = Repo.get!(YbiraFile, file.id)

          %{file_id: file.id, tekoa_public_id: scope.tekoa.public_id}
          |> Rendition.new()
          |> Oban.insert()
          |> case do
            {:ok, _job} -> :ok
            {:error, reason} -> {:error, reason}
          end
        end

        assert {:ok, file} = Ybira.upload_with_success(scope, upload_path, [], callback)
        assert file.mime == "image/jpeg"

        assert [%Oban.Job{args: %{"file_id" => file_id}}] =
                 rendition_jobs()

        assert file_id == file.id
      end)
    end
  end

  test "callback exception rolls back the upload and removes its unreferenced blob" do
    tekoa = tekoa_fixture()
    scope = Scope.new(active_ava_fixture(tekoa), tekoa)
    contents = "callback exception"
    upload_path = tmp_upload_fixture(contents, "exception.txt")
    cid = Cid.from_data(contents, Cid.raw())

    assert_raise RuntimeError, "completion failed", fn ->
      Ybira.upload_with_success(scope, upload_path, [], fn _file ->
        raise "completion failed"
      end)
    end

    assert {:error, :not_found} = Disk.fetch(Taina.Blobs.new(), cid)

    assert {:ok, state} =
             Repo.with_tekoa(scope.tekoa.public_id, fn ->
               {:ok,
                %{
                  files: Repo.aggregate(YbiraFile, :count),
                  records: Repo.aggregate(Ypy.Ybira.Record, :count),
                  used_bytes: Repo.get!(Tekoa, scope.tekoa.id).storage_used_bytes,
                  mural: Store.cadeia(Repo, scope.tekoa.id)
                }}
             end)

    assert state == %{files: 0, records: 0, used_bytes: 0, mural: []}
  end

  test "blob changed after hashing removes the written CID, not the hashed CID" do
    scope = scope_fixture()
    original = "contents hashed before waiting for BlobLock"
    replacement = "different contents written under the lock"
    upload_path = tmp_upload_fixture(original, "changing.txt")
    original_cid = Cid.from_data(original, Cid.raw())
    replacement_cid = Cid.from_data(replacement, Cid.raw())
    blob_store = Taina.Blobs.new()
    assert {:ok, ^original_cid} = Disk.put(blob_store, original)

    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        receive do
          :upload -> send(parent, {:upload_result, Ybira.upload(scope, upload_path)})
        end
      end)

    :ok = Sandbox.allow(Repo, self(), pid)
    :erlang.trace(pid, true, [:send])

    BlobLock.run(Cid.to_string(original_cid), fn ->
      send(pid, :upload)

      assert_receive {:trace, ^pid, :send, {:"$gen_call", _from, {:lock, cid}}, _to}
      assert cid == Cid.to_string(original_cid)

      :ok = :file.write_file(upload_path, replacement)
    end)

    assert_receive {:upload_result, {:error, :blob_changed}}
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
    assert {:ok, ^original} = Disk.fetch(blob_store, original_cid)
    assert {:error, :not_found} = Disk.fetch(blob_store, replacement_cid)
    assert {:ok, %{items: []}} = Ybira.list_files(scope)
  end

  defp rendition_jobs do
    Repo.all(
      from(job in Oban.Job,
        where: job.worker == ^inspect(Rendition) and job.queue == "renditions"
      )
    )
  end

  describe "get_file/2" do
    test "finds a file by public_id within the scope's tekoa" do
      scope = scope_fixture()
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture())

      assert {:ok, found} = Ybira.get_file(scope, file.rkey)
      assert found.id == file.id
    end

    test "returns not_found for unknown public_id" do
      scope = scope_fixture()

      assert {:error, :not_found} = Ybira.get_file(scope, "desconhecido1")
    end
  end

  describe "list_files/3" do
    test "lists root files, newest first" do
      scope = scope_fixture()
      {:ok, _a} = Ybira.upload(scope, tmp_upload_fixture("a", "a.txt"))
      {:ok, b} = Ybira.upload(scope, tmp_upload_fixture("b", "b.txt"))

      assert {:ok, %{items: files, next_cursor: nil}} = Ybira.list_files(scope)
      assert Enum.count_until(files, 3) == 2
      assert hd(files).id == b.id
    end

    test "returns an empty page when there are no files" do
      scope = scope_fixture()

      assert {:ok, %{items: [], next_cursor: nil}} = Ybira.list_files(scope)
    end

    test "paginates with an opaque keyset cursor" do
      scope = scope_fixture()
      {:ok, a} = Ybira.upload(scope, tmp_upload_fixture("a", "a.txt"))
      {:ok, b} = Ybira.upload(scope, tmp_upload_fixture("b", "b.txt"))
      {:ok, c} = Ybira.upload(scope, tmp_upload_fixture("c", "c.txt"))

      assert {:ok, %{items: [first, second], next_cursor: cursor}} =
               Ybira.list_files(scope, nil, limit: 2)

      assert [first.id, second.id] == [c.id, b.id]
      assert is_binary(cursor) and byte_size(cursor) > 0

      assert {:ok, %{items: [third], next_cursor: nil}} =
               Ybira.list_files(scope, nil, limit: 2, after_cursor: cursor)

      assert third.id == a.id
    end
  end

  describe "delete_file/2 (soft delete)" do
    test "moves the file to trash, keeps bytes on disk and quota unchanged" do
      scope = scope_fixture()
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture())

      assert {:ok, deleted} = Ybira.delete_file(scope, file.rkey)
      assert deleted.id == file.id
      assert deleted.apagado_em
      assert {:ok, path} = Ybira.blob_path(file)
      assert File.exists?(path)
      assert {:error, :not_found} = Ybira.get_file(scope, file.rkey)
      assert {:ok, %{items: []}} = Ybira.list_files(scope)

      tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
      assert tekoa.storage_used_bytes == file.tamanho
    end

    test "only the owner can delete" do
      scope = scope_fixture()
      other = ava_fixture(scope.tekoa)
      other_scope = Scope.new(other, scope.tekoa)
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture())

      assert {:error, :not_owner} = Ybira.delete_file(other_scope, file.rkey)
      assert {:ok, _} = Ybira.get_file(scope, file.rkey)
    end
  end

  describe "restore_file/2 and list_trash/2" do
    test "trashed file shows in trash, not in listing, and can be restored" do
      scope = scope_fixture()
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture())
      {:ok, _} = Ybira.delete_file(scope, file.rkey)

      assert {:ok, %{items: [trashed]}} = Ybira.list_trash(scope)
      assert trashed.id == file.id
      assert {:ok, %{items: []}} = Ybira.list_files(scope)

      assert {:ok, restored} = Ybira.restore_file(scope, file.rkey)
      refute restored.apagado_em
      assert {:ok, %{items: [back]}} = Ybira.list_files(scope)
      assert back.id == file.id
      assert {:ok, %{items: []}} = Ybira.list_trash(scope)
    end

    test "restore returns not_found for a file that is not trashed" do
      scope = scope_fixture()
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture())

      assert {:error, :invalid_status} = Ybira.restore_file(scope, file.rkey)
    end

    test "trash stays owner-only: the zelador does not see a morador's trash" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      morador_scope = tekoa |> active_ava_fixture() |> Scope.new(tekoa)
      zelador_scope = Scope.new(zelador, tekoa)

      {:ok, file} = Ybira.upload(morador_scope, tmp_upload_fixture("x", "arquivo_da_casa.txt"))
      {:ok, _} = Ybira.delete_file(morador_scope, file.rkey)

      assert {:ok, %{items: []}} = Ybira.list_trash(zelador_scope)
      assert {:ok, %{items: [trashed]}} = Ybira.list_trash(morador_scope)
      assert trashed.id == file.id
    end
  end

  describe "restore_file/2 reparent (C2)" do
    @tag capture_log: true
    test "a file restored while its folder is in the trash comes back visible at the root" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "ferias"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "foto.txt"), folder_rkey: folder.rkey)

      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

      assert {:ok, restored} = Ybira.restore_file(scope, file.rkey)
      assert is_nil(restored.apagado_em)
      assert is_nil(restored.folder_id)

      # Visível de novo: na raiz, não escondido dentro de pasta apagada.
      assert {:ok, %{items: [root_file]}} = Ybira.list_files(scope)
      assert root_file.id == file.id
      assert {:ok, %{items: []}} = Ybira.list_trash(scope)
    end

    test "a file whose folder is alive stays inside it" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "destino"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "x.txt"), folder_rkey: folder.rkey)

      {:ok, _} = Ybira.delete_file(scope, file.rkey)

      assert {:ok, restored} = Ybira.restore_file(scope, file.rkey)
      assert restored.folder_id == folder.id
    end

    test "a pasta na lixeira nao vira o folder do arquivo" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "sumida"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "x.txt"), folder_rkey: folder.rkey)

      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

      # Pasta na lixeira não resolve (o contrato quer `folder: nil`), sozinho
      # ou em lote: o caminho de um arquivo só já era assim, o lote não era.
      assert {:error, :not_found} = Ybira.file_folder_rkey(scope, file)
      assert {:ok, rkeys} = Ybira.files_folder_rkeys(scope, [file])
      assert is_nil(rkeys[file.id])
    end
  end

  describe "restore_folder/2" do
    test "restores the folder with the subtree deleted together with it" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "ferias"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "praia", parent_rkey: folder.rkey})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "foto.txt"), folder_rkey: child.rkey)

      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)
      assert {:error, :not_found} = Ybira.get_file(scope, file.rkey)

      assert {:ok, restored} = Ybira.restore_folder(scope, folder.rkey)
      assert restored.id == folder.id
      assert is_nil(restored.apagado_em)
      assert {:ok, _} = Ybira.get_folder(scope, child.rkey)
      assert {:ok, _} = Ybira.get_file(scope, file.rkey)

      # O arquivo volta DENTRO da pasta: a subpasta na listagem da raiz, o
      # arquivo na listagem da subpasta.
      assert {:ok, %{folders: [child_folder], files: []}} =
               Ybira.list_folder_contents(scope, folder.rkey)

      assert child_folder.id == child.id

      assert {:ok, %{files: [listed]}} = Ybira.list_folder_contents(scope, child.rkey)
      assert listed.id == file.id
      assert {:ok, %{items: []}} = Ybira.list_trash(scope)
      assert {:ok, []} = Ybira.list_trash_folders(scope)
    end

    @tag capture_log: true
    test "a folder restored while its own parent is trashed comes back at the root" do
      scope = scope_fixture()
      {:ok, parent} = Ybira.create_folder(scope, %{name: "pai"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "filho", parent_rkey: parent.rkey})

      {:ok, :deleted} = Ybira.delete_folder(scope, parent.rkey)

      assert {:ok, restored} = Ybira.restore_folder(scope, child.rkey)
      assert is_nil(restored.parent_id)

      # A pasta-filha voltou visível na raiz; o pai continua na lixeira.
      assert {:ok, %{folders: [root_folder]}} = Ybira.list_folder_contents(scope, nil)
      assert root_folder.id == child.id
      assert {:ok, [trashed]} = Ybira.list_trash_folders(scope)
      assert trashed.id == parent.id
    end

    @tag capture_log: true
    test "a file deleted on its own before the folder delete stays in the trash" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "ferias"})
      {:ok, gone} = Ybira.upload(scope, tmp_upload_fixture("a", "apagado_antes.txt"), folder_rkey: folder.rkey)
      {:ok, kept} = Ybira.upload(scope, tmp_upload_fixture("b", "foto.txt"), folder_rkey: folder.rkey)

      {:ok, _} = Ybira.delete_file(scope, gone.rkey)
      backdate(YbiraFile, gone.id, days_ago(1))
      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

      assert {:ok, _} = Ybira.restore_folder(scope, folder.rkey)

      # O "apagado_antes" tinha outro `apagado_em`: não volta com a pasta.
      assert {:ok, %{items: [trashed]}} = Ybira.list_trash(scope)
      assert trashed.id == gone.id
      assert {:ok, restored_kept} = Ybira.get_file(scope, kept.rkey)
      assert restored_kept.folder_id == folder.id
    end

    @tag capture_log: true
    test "a file deleted on its own in the SAME second as the folder delete stays in the trash" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "ferias"})
      {:ok, gone} = Ybira.upload(scope, tmp_upload_fixture("a", "apagado_junto.txt"), folder_rkey: folder.rkey)
      {:ok, kept} = Ybira.upload(scope, tmp_upload_fixture("b", "foto.txt"), folder_rkey: folder.rkey)

      # `agora/0` trunca ao segundo: os dois deletes caem no MESMO segundo
      # (o backdate fixa o do arquivo no segundo corrente, sem depender do
      # relogio entre as duas chamadas).
      {:ok, _} = Ybira.delete_file(scope, gone.rkey)
      backdate(YbiraFile, gone.id, DateTime.truncate(DateTime.utc_now(), :second))
      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

      assert {:ok, _} = Ybira.restore_folder(scope, folder.rkey)

      # O carimbo do lote da pasta é ESTRITAMENTE maior que o do arquivo: o
      # restauro casa pelo `apagado_em` exato da pasta e o arquivo apagado
      # por conta própria fica na lixeira.
      assert {:ok, %{items: [trashed]}} = Ybira.list_trash(scope)
      assert trashed.id == gone.id
      assert {:ok, restored_kept} = Ybira.get_file(scope, kept.rkey)
      assert restored_kept.folder_id == folder.id
    end

    test "only the owner restores, and only what is in the trash" do
      tekoa = tekoa_fixture()
      dona = active_ava_fixture(tekoa)
      other = active_ava_fixture(tekoa)
      dona_scope = Scope.new(dona, tekoa)
      other_scope = Scope.new(other, tekoa)

      {:ok, folder} = Ybira.create_folder(dona_scope, %{name: "casa dela"})

      assert {:error, :invalid_status} = Ybira.restore_folder(dona_scope, folder.rkey)
      assert {:error, :not_found} = Ybira.restore_folder(dona_scope, "naoexiste12")

      {:ok, :deleted} = Ybira.delete_folder(dona_scope, folder.rkey)
      assert {:error, :not_found} = Ybira.restore_folder(other_scope, folder.rkey)
    end
  end

  describe "trash_stats/1" do
    test "aggregates the tekoa's trash in count and bytes, without owners" do
      tekoa = tekoa_fixture()
      a = active_ava_fixture(tekoa)
      b = active_ava_fixture(tekoa)

      {:ok, f1} = Ybira.upload(Scope.new(a, tekoa), tmp_upload_fixture("aaa", "a.txt"))
      {:ok, f2} = Ybira.upload(Scope.new(b, tekoa), tmp_upload_fixture("bbbbb", "b.txt"))
      {:ok, _} = Ybira.delete_file(Scope.new(a, tekoa), f1.rkey)
      {:ok, _} = Ybira.delete_file(Scope.new(b, tekoa), f2.rkey)

      assert {:ok, stats} = Ybira.trash_stats(Scope.new(a, tekoa))
      assert stats.count == 2
      assert stats.bytes == f1.tamanho + f2.tamanho
    end

    test "empty trash aggregates to zero" do
      scope = scope_fixture()

      assert {:ok, %{count: 0, bytes: 0}} = Ybira.trash_stats(scope)
    end
  end

  describe "upload/3 MIME detection (magic bytes)" do
    # PNG magic bytes sem corpo válido: o rendition inline falha ao abrir e loga.
    @tag capture_log: true
    test "detects PNG by magic bytes regardless of extension" do
      scope = scope_fixture()
      png = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0>>
      upload_path = tmp_upload_fixture(png, "nao_eh_texto.txt")

      assert {:ok, file} = Ybira.upload(scope, upload_path)
      assert file.mime == "image/png"
    end

    test "detects PDF by magic bytes" do
      scope = scope_fixture()
      upload_path = tmp_upload_fixture("%PDF-1.7\n...", "doc.bin")

      assert {:ok, file} = Ybira.upload(scope, upload_path)
      assert file.mime == "application/pdf"
    end

    test "rejects executables disguised with an allowed extension" do
      scope = scope_fixture()
      # Cabeçalho "MZ" de um executável Windows, com extensão .jpg.
      upload_path = tmp_upload_fixture(<<0x4D, 0x5A, 0x90, 0x00, "rest">>, "foto.jpg")

      assert {:error, :mime_not_allowed} = Ybira.upload(scope, upload_path)
      tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
      assert tekoa.storage_used_bytes == 0
    end

    test "detects Matroska by magic bytes and labels it honestly" do
      scope = scope_fixture()
      mkv = <<0x1A, 0x45, 0xDF, 0xA3, 0x8B, 0x42, 0x82, 0x88, "matroska">>
      upload_path = tmp_upload_fixture(mkv, "filme.bin")

      assert {:ok, file} = Ybira.upload(scope, upload_path)
      assert file.mime == "video/x-matroska"
    end

    test "rejects unsafe relative folder paths" do
      scope = scope_fixture()

      for relative_path <- ["../fora.txt", "/raiz/arquivo.txt", "pasta//arquivo.txt"] do
        assert {:error, :invalid_relative_path} =
                 Ybira.upload(scope, tmp_upload_fixture("texto", "arquivo.txt"), relative_path: relative_path)
      end

      assert {:ok, %{items: []}} = Ybira.list_files(scope)
      assert {:ok, []} = Ybira.list_folders(scope)
    end
  end

  describe "folder CRUD" do
    test "creates, renames and nests folders" do
      scope = scope_fixture()

      assert {:ok, parent} = Ybira.create_folder(scope, %{name: "Documentos"})
      assert parent.nome == "Documentos"
      assert is_nil(parent.parent_id)

      assert {:ok, child} =
               Ybira.create_folder(scope, %{name: "Fotos", parent_rkey: parent.rkey})

      assert child.parent_id == parent.id

      assert {:ok, renamed} = Ybira.rename_folder(scope, parent.rkey, "Arquivo")
      assert renamed.nome == "Arquivo"

      assert {:ok, found} = Ybira.get_folder(scope, parent.rkey)
      assert found.nome == "Arquivo"
    end

    test "create_folder with an unknown parent returns not_found" do
      scope = scope_fixture()

      assert {:error, :not_found} =
               Ybira.create_folder(scope, %{name: "x", parent_rkey: "naoexiste12"})
    end

    test "move_folder rejects circular references" do
      scope = scope_fixture()
      {:ok, parent} = Ybira.create_folder(scope, %{name: "pai"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "filho", parent_rkey: parent.rkey})

      assert {:error, :circular_reference} =
               Ybira.move_folder(scope, parent.rkey, child.rkey)

      assert {:error, :circular_reference} =
               Ybira.move_folder(scope, parent.rkey, parent.rkey)
    end

    test "delete_folder soft-deletes the folder, its files and subfolders" do
      scope = scope_fixture()
      {:ok, parent} = Ybira.create_folder(scope, %{name: "pai"})
      {:ok, child} = Ybira.create_folder(scope, %{name: "filho", parent_rkey: parent.rkey})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "x.txt"), folder_rkey: child.rkey)

      assert {:ok, :deleted} = Ybira.delete_folder(scope, parent.rkey)

      assert {:error, :not_found} = Ybira.get_folder(scope, parent.rkey)
      assert {:error, :not_found} = Ybira.get_folder(scope, child.rkey)
      assert {:error, :not_found} = Ybira.get_file(scope, file.rkey)
      # Bytes ficam no disco até o PurgeTrash (não recupera cota agora).
      assert {:ok, path} = Ybira.blob_path(file)
      assert File.exists?(path)
    end
  end

  describe "move_file/3 and list_folder_contents/3" do
    test "moves a file into a folder and lists folder contents" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "destino"})
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("x", "x.txt"))

      assert {:ok, moved} = Ybira.move_file(scope, file.rkey, folder.rkey)
      assert moved.folder_id == folder.id

      assert {:ok, %{folders: [], files: [listed], next_cursor: nil}} =
               Ybira.list_folder_contents(scope, folder.rkey)

      assert listed.id == file.id

      # Saiu da raiz.
      assert {:ok, %{items: []}} = Ybira.list_files(scope)
    end

    test "root listing shows folders and paginates files" do
      scope = scope_fixture()
      {:ok, _folder} = Ybira.create_folder(scope, %{name: "uma pasta"})
      {:ok, _a} = Ybira.upload(scope, tmp_upload_fixture("a", "a.txt"))
      {:ok, _b} = Ybira.upload(scope, tmp_upload_fixture("b", "b.txt"))
      {:ok, _c} = Ybira.upload(scope, tmp_upload_fixture("c", "c.txt"))

      assert {:ok, %{folders: [folder], files: files, next_cursor: cursor}} =
               Ybira.list_folder_contents(scope, nil, limit: 2)

      assert folder.nome == "uma pasta"
      assert Enum.count_until(files, 3) == 2
      # Paginação por offset: next_cursor é o próximo deslocamento (inteiro).
      assert cursor == 2

      assert {:ok, %{files: [_last], next_cursor: nil}} =
               Ybira.list_folder_contents(scope, nil, limit: 2, offset: cursor)
    end
  end

  describe "list_folder_contents/3 sorting" do
    test "ordena arquivos e pastas por nome sem diferenciar maiúsculas" do
      scope = scope_fixture()
      {:ok, _folder_b} = Ybira.create_folder(scope, %{name: "banana"})
      {:ok, _folder_a} = Ybira.create_folder(scope, %{name: "Abacate"})
      {:ok, _file_b} = Ybira.upload(scope, tmp_upload_fixture("b", "banana.txt"))
      {:ok, _file_a} = Ybira.upload(scope, tmp_upload_fixture("a", "Abacate.txt"))

      assert {:ok, %{folders: folders, files: files}} =
               Ybira.list_folder_contents(scope, nil, sort: {:name, :asc})

      assert Enum.map(folders, & &1.nome) == ["Abacate", "banana"]
      assert Enum.map(files, & &1.nome) == ["Abacate.txt", "banana.txt"]
    end

    test "ordena arquivos por tamanho, maiores primeiro, e pastas por nome" do
      scope = scope_fixture()
      {:ok, _folder_b} = Ybira.create_folder(scope, %{name: "beta"})
      {:ok, _folder_a} = Ybira.create_folder(scope, %{name: "alfa"})
      {:ok, small} = Ybira.upload(scope, tmp_upload_fixture("x", "pequeno.txt"))
      {:ok, big} = Ybira.upload(scope, tmp_upload_fixture("conteudo bem maior", "grande.txt"))
      {:ok, medium} = Ybira.upload(scope, tmp_upload_fixture("medio", "medio.txt"))

      assert {:ok, %{folders: folders, files: files}} =
               Ybira.list_folder_contents(scope, nil, sort: {:size, :desc})

      assert Enum.map(folders, & &1.nome) == ["alfa", "beta"]
      assert Enum.map(files, & &1.id) == [big.id, medium.id, small.id]
    end

    test "ordena arquivos e pastas por data, mais recentes primeiro" do
      scope = scope_fixture()
      {:ok, older_folder} = Ybira.create_folder(scope, %{name: "antiga"})
      {:ok, newer_folder} = Ybira.create_folder(scope, %{name: "nova"})
      {:ok, older_file} = Ybira.upload(scope, tmp_upload_fixture("a", "antigo.txt"))
      {:ok, newer_file} = Ybira.upload(scope, tmp_upload_fixture("b", "novo.txt"))

      now = DateTime.utc_now()
      set_inserted_at(Folder, older_folder.id, DateTime.shift(now, day: -2))
      set_inserted_at(Folder, newer_folder.id, now)
      set_inserted_at(YbiraFile, older_file.id, DateTime.shift(now, day: -2))
      set_inserted_at(YbiraFile, newer_file.id, now)

      assert {:ok, %{folders: folders, files: files}} =
               Ybira.list_folder_contents(scope, nil, sort: {:date, :desc})

      assert Enum.map(folders, & &1.nome) == ["nova", "antiga"]
      assert Enum.map(files, & &1.id) == [newer_file.id, older_file.id]
    end
  end

  describe "storage_stats/1" do
    test "reports used and quota bytes for the tekoa" do
      tekoa = tekoa_fixture(%{storage_quota_bytes: 1000})
      scope = tekoa |> ava_fixture() |> Scope.new(tekoa)
      {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("12345", "n.txt"))

      assert {:ok, %{used_bytes: used, quota_bytes: 1000}} = Ybira.storage_stats(scope)
      assert used == file.tamanho
    end
  end

  describe "prepare_query guard" do
    test "raises when querying tenant tables outside with_tekoa" do
      assert_raise RuntimeError, ~r/fora do contexto de Tekoa/, fn ->
        Repo.all(YbiraFile)
      end
    end

    test "allows system queries with skip_tekoa_id" do
      assert Repo.all(YbiraFile, skip_tekoa_id: true) == []
    end
  end

  describe "single-tekoa enforcement" do
    test "refuses a second tekoa at the database level" do
      tekoa_fixture()

      # A trava e politica do box (RFC_006 D11): indice unico no banco, nao
      # invariante do kernel. O changeset do kernel nao conhece o indice do
      # box, entao a violacao vem crua como ConstraintError.
      changeset =
        Tekoa.changeset(%Tekoa{}, %{
          name: "Segunda Tekoa",
          domain: "outra.test",
          storage_quota_bytes: 1024
        })

      assert_raise Ecto.ConstraintError, ~r/single_tekoa_enforcement/, fn ->
        Repo.insert(changeset)
      end
    end
  end

  # --- ZEETECH-69: zonas casa/praca ---

  # Tres avas ativos numa unica Tekoa: A (dono), B (outro morador), Z (zelador).
  defp three_avas do
    tekoa = tekoa_fixture()
    a = active_ava_fixture(tekoa)
    b = active_ava_fixture(tekoa)
    z = zelador_fixture(tekoa)
    {tekoa, Scope.new(a, tekoa), Scope.new(b, tekoa), Scope.new(z, tekoa)}
  end

  describe "zona padrao" do
    test "a new file starts in :casa" do
      {_tekoa, a, _b, _z} = three_avas()

      assert {:ok, file} = Ybira.upload(a, tmp_upload_fixture())
      assert file.zona == :casa
    end
  end

  describe "publicar_file/2 e tirar_file_da_praca/2" do
    test "round-trip casa -> praca -> casa" do
      {_tekoa, a, _b, _z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:ok, %{zona: :praca}} = Ybira.publicar_file(a, file.rkey)
      assert {:ok, %{zona: :casa}} = Ybira.tirar_file_da_praca(a, file.rkey)
    end

    test "only the owner can publish; another morador and the zelador get not_owner" do
      {_tekoa, a, b, z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      # O guard do kernel distingue dono de nao-dono (:not_owner), o mesmo
      # resultado de :not_found para quem olha.
      assert {:error, :not_owner} = Ybira.publicar_file(b, file.rkey)
      assert {:error, :not_owner} = Ybira.publicar_file(z, file.rkey)
    end

    test "publishing is idempotent" do
      {_tekoa, a, _b, _z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:ok, %{zona: :praca}} = Ybira.publicar_file(a, file.rkey)
      assert {:ok, %{zona: :praca}} = Ybira.publicar_file(a, file.rkey)
    end
  end

  describe "publicar_folder/2 e tirar_folder_da_praca/2" do
    test "round-trip and owner-gating" do
      {_tekoa, a, b, z} = three_avas()
      {:ok, folder} = Ybira.create_folder(a, %{name: "publica"})

      assert {:ok, %{zona: :praca}} = Ybira.publicar_folder(a, folder.rkey)
      assert {:ok, %{zona: :casa}} = Ybira.tirar_folder_da_praca(a, folder.rkey)

      assert {:error, :not_owner} = Ybira.publicar_folder(b, folder.rkey)
      assert {:error, :not_owner} = Ybira.publicar_folder(z, folder.rkey)
    end

    test "publishing and unpublishing a folder cascades to its children" do
      {_tekoa, a, _b, _z} = three_avas()
      {:ok, folder} = Ybira.create_folder(a, %{name: "album"})
      {:ok, child} = Ybira.upload(a, tmp_upload_fixture(), folder_rkey: folder.rkey)

      assert {:ok, %{zona: :praca}} = Ybira.publicar_folder(a, folder.rkey)

      assert {:ok, refetched} = Ybira.get_file(a, child.rkey)
      assert refetched.zona == :praca

      assert {:ok, %{zona: :casa}} = Ybira.tirar_folder_da_praca(a, folder.rkey)
      assert {:ok, refetched} = Ybira.get_file(a, child.rkey)
      assert refetched.zona == :casa
    end
  end

  describe "move_file/3 keeps zona" do
    test "moving a casa file into a praca folder leaves the file in :casa" do
      {_tekoa, a, _b, _z} = three_avas()
      {:ok, folder} = Ybira.create_folder(a, %{name: "destino"})
      {:ok, _} = Ybira.publicar_folder(a, folder.rkey)
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:ok, moved} = Ybira.move_file(a, file.rkey, folder.rkey)
      assert moved.zona == :casa
    end
  end

  describe "read rule across zones" do
    test "praca item is readable by any morador and the zelador" do
      {_tekoa, a, b, z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())
      {:ok, _} = Ybira.publicar_file(a, file.rkey)

      assert {:ok, _} = Ybira.get_file(b, file.rkey)
      assert {:ok, _} = Ybira.get_file(z, file.rkey)

      assert file.rkey in listed_file_ids(Ybira.list_files(b))
      assert file.rkey in listed_file_ids(Ybira.list_files(z))
      assert file.rkey in recent_ids(Ybira.list_recent(b))
    end

    test "casa item is readable only by the owner" do
      {_tekoa, a, b, z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:ok, _} = Ybira.get_file(a, file.rkey)
      assert file.rkey in listed_file_ids(Ybira.list_files(a))

      assert {:error, :forbidden} = Ybira.get_file(b, file.rkey)
      assert {:error, :forbidden} = Ybira.get_file(z, file.rkey)

      refute file.rkey in listed_file_ids(Ybira.list_files(b))
      refute file.rkey in listed_file_ids(Ybira.list_files(z))
    end

    test "casa item is readable by an Ava with an explicit :read grant" do
      {tekoa, a, b, _z} = three_avas()
      c = Scope.new(active_ava_fixture(tekoa), tekoa)
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      {:ok, _} = Maraca.conceder(a, "ypy.file.v0", file.rkey, b.ava)

      assert {:ok, _} = Ybira.get_file(b, file.rkey)
      assert file.rkey in listed_file_ids(Ybira.list_files(b))

      assert {:error, :forbidden} = Ybira.get_file(c, file.rkey)
      refute file.rkey in listed_file_ids(Ybira.list_files(c))
    end

    test "the zelador has no shortcut into another resident's casa" do
      {_tekoa, a, _b, z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:error, :forbidden} = Ybira.get_file(z, file.rkey)

      refute file.rkey in listed_file_ids(Ybira.list_files(z))
      refute file.rkey in recent_ids(Ybira.list_recent(z))

      {:ok, %{files: files}} = Ybira.list_folder_contents(z)
      refute file.rkey in Enum.map(files, & &1.rkey)
    end

    test ":forbidden is distinct from :not_found" do
      {_tekoa, a, b, _z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())

      assert {:error, :forbidden} = Ybira.get_file(b, file.rkey)
      assert {:error, :not_found} = Ybira.get_file(b, "inexistente12")
    end

    test "casa folder is hidden from other moradores in list_folders" do
      {_tekoa, a, b, _z} = three_avas()
      {:ok, casa} = Ybira.create_folder(a, %{name: "privada"})
      {:ok, praca} = Ybira.create_folder(a, %{name: "publica"})
      {:ok, _} = Ybira.publicar_folder(a, praca.rkey)

      {:ok, folders} = Ybira.list_folders(b)
      ids = Enum.map(folders, & &1.rkey)
      assert praca.rkey in ids
      # --- ZEETECH-70: regra de leitura das duas zonas ---
      refute casa.rkey in ids
    end

    test "a praca folder does not leak its casa children when another morador lists it" do
      {_tekoa, a, b, _z} = three_avas()
      {:ok, folder} = Ybira.create_folder(a, %{name: "album"})
      {:ok, _} = Ybira.publicar_folder(a, folder.rkey)
      {:ok, child} = Ybira.upload(a, tmp_upload_fixture(), folder_rkey: folder.rkey)

      {:ok, %{files: files}} = Ybira.list_folder_contents(b, folder.rkey)
      refute child.rkey in Enum.map(files, & &1.rkey)
    end
  end

  defp listed_file_ids({:ok, %{items: items}}), do: Enum.map(items, & &1.rkey)
  defp recent_ids({:ok, files}), do: Enum.map(files, & &1.rkey)

  defp days_ago(n), do: DateTime.shift(DateTime.utc_now(), day: -n)

  defp backdate(schema, id, apagado_em) do
    Repo.update_all(
      from(r in schema, where: r.id == ^id),
      [set: [apagado_em: apagado_em]],
      skip_tekoa_id: true
    )
  end

  defp set_inserted_at(schema, id, inserted_at) do
    Repo.update_all(
      from(r in schema, where: r.id == ^id),
      [set: [inserted_at: inserted_at]],
      skip_tekoa_id: true
    )
  end

  describe "fetch_access_target/2" do
    test "forbidden casa returns the owner, file id and filename" do
      {tekoa, a, b, _z} = three_avas()
      {:ok, file} = Ybira.upload(a, tmp_upload_fixture("oi", "particular.txt"))

      assert {:ok, target} = Ybira.fetch_access_target(b, file.rkey)
      assert target.owner.id == a.ava.id
      assert target.rkey == file.rkey
      assert target.nome == "particular.txt"
      # `request_access/5` precisa do dono com a Tekoa carregada.
      assert %Tekoa{id: tekoa_id} = target.owner.tekoa
      assert tekoa_id == tekoa.id
    end

    test "praca, own and granted files are already readable" do
      {tekoa, a, b, _z} = three_avas()
      c = Scope.new(active_ava_fixture(tekoa), tekoa)

      {:ok, praca} = Ybira.upload(a, tmp_upload_fixture())
      {:ok, _} = Ybira.publicar_file(a, praca.rkey)
      assert {:error, :already_readable} = Ybira.fetch_access_target(b, praca.rkey)

      {:ok, own} = Ybira.upload(a, tmp_upload_fixture())
      assert {:error, :already_readable} = Ybira.fetch_access_target(a, own.rkey)

      {:ok, granted} = Ybira.upload(a, tmp_upload_fixture())
      {:ok, _} = Maraca.conceder(a, "ypy.file.v0", granted.rkey, c.ava)
      assert {:error, :already_readable} = Ybira.fetch_access_target(c, granted.rkey)
    end

    test "missing and deleted files are not found" do
      {_tekoa, a, b, _z} = three_avas()

      assert {:error, :not_found} = Ybira.fetch_access_target(b, "inexistente12")

      {:ok, file} = Ybira.upload(a, tmp_upload_fixture())
      {:ok, _} = Ybira.delete_file(a, file.rkey)
      assert {:error, :not_found} = Ybira.fetch_access_target(b, file.rkey)
    end
  end

  # --- ZEETECH-71: alvo do pedido de acesso (RFC_003 D4) ---
  describe "folder_item_counts/2" do
    test "conta subpastas e arquivos por pasta, sem a lixeira" do
      scope = scope_fixture()
      {:ok, atas} = Ybira.create_folder(scope, %{name: "Atas"})
      {:ok, _sub} = Ybira.create_folder(scope, %{name: "2026", parent_rkey: atas.rkey})
      {:ok, _vivo} = Ybira.upload(scope, tmp_upload_fixture(), folder_rkey: atas.rkey)
      {:ok, lixo} = Ybira.upload(scope, tmp_upload_fixture(), folder_rkey: atas.rkey)
      {:ok, _} = Ybira.delete_file(scope, lixo.rkey)
      {:ok, vazia} = Ybira.create_folder(scope, %{name: "Vazia"})

      assert {:ok, counts} = Ybira.folder_item_counts(scope, [atas.id, vazia.id])
      assert counts[atas.id] == 2
      assert counts[vazia.id] == 0
    end

    test "sem pasta nenhuma devolve mapa vazio, sem consultar o banco" do
      assert {:ok, %{}} = Ybira.folder_item_counts(scope_fixture(), [])
    end
  end
end
