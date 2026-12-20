defmodule Taina.Ybira.Workers.PurgeTrashTest do
  use Taina.DataCase, async: true

  import Taina.Fixtures

  alias Taina.Jaci.Photo
  alias Taina.Scope
  alias Taina.Ybira
  alias Taina.Ybira.BlobGc
  alias Taina.Ybira.HashTombstone
  alias Taina.Ybira.Workers.PurgeTrash
  alias Ypy.Maraca.Tekoa
  alias Ypy.Ybira.File, as: YbiraFile
  alias Ypy.Ybira.Folder

  @seconds_per_day 86_400
  @large_purge_count 1_001

  test "purges files trashed before the 30-day cutoff and reclaims their quota" do
    scope = scope_fixture()
    {:ok, old} = Ybira.upload(scope, tmp_upload_fixture("antigo", "old.txt"))
    {:ok, recent} = Ybira.upload(scope, tmp_upload_fixture("recente", "new.txt"))

    {:ok, _} = Ybira.delete_file(scope, old.rkey)
    {:ok, _} = Ybira.delete_file(scope, recent.rkey)

    backdate(YbiraFile, old.id, days_ago(31))
    backdate(YbiraFile, recent.id, days_ago(5))

    assert :ok = PurgeTrash.perform(%Oban.Job{args: %{}})

    # O blob nao sai inline: vai para a fila do GC diferido (a corrida da
    # dedup). O que sai agora e o registro e a cota.
    assert blob_on_disk?(old)
    assert blob_on_disk?(recent)
    refute Repo.get(YbiraFile, old.id, skip_tekoa_id: true)
    assert Repo.get(YbiraFile, recent.id, skip_tekoa_id: true)
    assert gc_row?(old.blob_cid)
    refute gc_row?(recent.blob_cid)

    tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
    assert tekoa.storage_used_bytes == recent.tamanho
  end

  test "purges a batch of expired files across owners and reclaims the summed quota" do
    scope = scope_fixture()
    other = ava_fixture(scope.tekoa)
    other_scope = Scope.new(other, scope.tekoa)

    {:ok, a} = Ybira.upload(scope, tmp_upload_fixture("aaa", "a.txt"))
    {:ok, b} = Ybira.upload(other_scope, tmp_upload_fixture("bbbbb", "b.txt"))
    {:ok, c} = Ybira.upload(scope, tmp_upload_fixture("cccccc", "c.txt"))
    {:ok, keep} = Ybira.upload(scope, tmp_upload_fixture("ddddddd", "keep.txt"))

    {:ok, _} = Ybira.delete_file(scope, a.rkey)
    {:ok, _} = Ybira.delete_file(other_scope, b.rkey)
    {:ok, _} = Ybira.delete_file(scope, c.rkey)
    {:ok, _} = Ybira.delete_file(scope, keep.rkey)

    backdate(YbiraFile, a.id, days_ago(31))
    backdate(YbiraFile, b.id, days_ago(40))
    backdate(YbiraFile, c.id, days_ago(31))
    backdate(YbiraFile, keep.id, days_ago(5))

    assert :ok = PurgeTrash.perform(%Oban.Job{args: %{}})

    assert blob_on_disk?(a)
    assert blob_on_disk?(b)
    assert blob_on_disk?(c)
    assert blob_on_disk?(keep)
    assert Repo.get(YbiraFile, keep.id, skip_tekoa_id: true)
    assert gc_row?(a.blob_cid) and gc_row?(b.blob_cid) and gc_row?(c.blob_cid)
    refute gc_row?(keep.blob_cid)
    assert hash_tombstone?(a)
    assert hash_tombstone?(b)
    assert hash_tombstone?(c)
    refute hash_tombstone?(keep)

    tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
    assert tekoa.storage_used_bytes == keep.tamanho
  end

  test "same bytes uploaded twice share the blob; purging one keeps the other's bytes" do
    scope = scope_fixture()
    {:ok, a} = Ybira.upload(scope, tmp_upload_fixture("iguais", "a.txt"))
    {:ok, b} = Ybira.upload(scope, tmp_upload_fixture("iguais", "b.txt"))

    # Endereçado por conteúdo: os mesmos bytes, mesmo CID, mesmo caminho.
    assert a.blob_cid == b.blob_cid

    {:ok, _} = Ybira.delete_file(scope, a.rkey)
    backdate(YbiraFile, a.id, days_ago(31))

    assert :ok = PurgeTrash.perform(%Oban.Job{args: %{}})

    refute Repo.get(YbiraFile, a.id, skip_tekoa_id: true)
    assert Repo.get(YbiraFile, b.id, skip_tekoa_id: true)
    assert blob_on_disk?(b)
    # O CID compartilhado também entra na fila: é o GC que decide, uma hora
    # depois, se sobrou referência viva.
    assert gc_row?(a.blob_cid)
  end

  test "system purge removes only the purged photo thumbnails and metadata" do
    scope = scope_fixture()
    image_path = tmp_image_fixture(filename: "shared.jpg")
    {:ok, purged_photo} = Ybira.upload(scope, image_path, filename: "purged.jpg")
    {:ok, live_photo} = Ybira.upload(scope, image_path, filename: "live.jpg")
    {:ok, document} = Ybira.upload(scope, tmp_upload_fixture("document", "notes.txt"))

    assert purged_photo.blob_cid == live_photo.blob_cid
    purged_thumbnails = photo_thumbnails(scope, purged_photo)
    live_thumbnails = photo_thumbnails(scope, live_photo)
    assert Enum.all?(Map.values(purged_thumbnails), &File.exists?/1)
    assert Enum.all?(Map.values(live_thumbnails), &File.exists?/1)

    {:ok, _} = Ybira.delete_file(scope, purged_photo.rkey)
    {:ok, _} = Ybira.delete_file(scope, document.rkey)
    backdate(YbiraFile, purged_photo.id, days_ago(31))
    backdate(YbiraFile, document.id, days_ago(31))

    assert {:ok, 2} = Ybira.purge_deleted_files(days_ago(30))

    refute Repo.get(YbiraFile, purged_photo.id, skip_tekoa_id: true)
    refute Repo.get(YbiraFile, document.id, skip_tekoa_id: true)
    refute photo_metadata_exists?(purged_photo.id)
    assert Repo.get(YbiraFile, live_photo.id, skip_tekoa_id: true)
    assert photo_metadata_exists?(live_photo.id)
    assert Enum.all?(Map.values(purged_thumbnails), &(not File.exists?(&1)))
    assert Enum.all?(Map.values(live_thumbnails), &File.exists?/1)
    assert blob_on_disk?(live_photo)
  end

  test "purges every row sharing a blob: the shared cid is queued once" do
    scope = scope_fixture()
    {:ok, a} = Ybira.upload(scope, tmp_upload_fixture("iguais", "a.txt"))
    {:ok, b} = Ybira.upload(scope, tmp_upload_fixture("iguais", "b.txt"))

    assert a.blob_cid == b.blob_cid

    {:ok, _} = Ybira.delete_file(scope, a.rkey)
    {:ok, _} = Ybira.delete_file(scope, b.rkey)
    backdate(YbiraFile, a.id, days_ago(31))
    backdate(YbiraFile, b.id, days_ago(31))

    assert :ok = PurgeTrash.perform(%Oban.Job{args: %{}})

    # Nenhuma linha sobrando referenciando o CID; os bytes ainda no disco,
    # agora só no julgamento do GC diferido.
    refute Repo.get(YbiraFile, a.id, skip_tekoa_id: true)
    refute Repo.get(YbiraFile, b.id, skip_tekoa_id: true)
    assert blob_on_disk?(a)
    assert gc_row?(a.blob_cid)
  end

  test "manual and system purges batch more than one thousand files" do
    scope = scope_fixture()
    {:ok, folder} = Ybira.create_folder(scope, %{name: "lote"})
    inserted_at = DateTime.truncate(DateTime.utc_now(), :second)
    deleted_at = DateTime.shift(inserted_at, second: -2 * @seconds_per_day)
    cutoff = DateTime.shift(inserted_at, second: -@seconds_per_day)

    files =
      Enum.map(1..(2 * @large_purge_count), fn index ->
        %{
          rkey: String.pad_leading(Integer.to_string(index), 13, "0"),
          cid: "record-#{index}",
          blob_cid: "blob-#{index}",
          nome: "purged-#{index}.txt",
          mime: "text/plain",
          tamanho: 1,
          hash: "hash-#{index}",
          zona: :casa,
          apagado_em: deleted_at,
          tekoa_id: scope.tekoa.id,
          dono_id: scope.ava.id,
          folder_id: if(index <= @large_purge_count, do: folder.id),
          effective_at: nil,
          inserted_at: inserted_at,
          updated_at: inserted_at
        }
      end)

    assert {:ok, inserted_count} =
             Repo.with_tekoa(scope.tekoa.public_id, fn ->
               {:ok, insert_file_batches(files)}
             end)

    assert inserted_count == 2 * @large_purge_count

    Repo.update_all(
      from(t in Tekoa, where: t.id == ^scope.tekoa.id),
      [set: [storage_used_bytes: 2 * @large_purge_count]],
      skip_tekoa_id: true
    )

    {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

    assert {:ok, %{folders: 1, files: @large_purge_count}} =
             Ybira.purge_trash_folder(scope, folder.rkey)

    assert {:ok, @large_purge_count} = Ybira.purge_deleted_files(cutoff)

    assert Repo.aggregate(
             from(t in HashTombstone, where: t.tekoa_id == ^scope.tekoa.id),
             :count,
             skip_tekoa_id: true
           ) == 2 * @large_purge_count

    assert Repo.aggregate(from(g in BlobGc), :count, skip_tekoa_id: true) == 2 * @large_purge_count

    tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
    assert tekoa.storage_used_bytes == 0
  end

  test "purges folders trashed before the cutoff, keeps the recent ones" do
    scope = scope_fixture()
    {:ok, old} = Ybira.create_folder(scope, %{name: "antiga"})
    {:ok, recent} = Ybira.create_folder(scope, %{name: "recente"})

    {:ok, :deleted} = Ybira.delete_folder(scope, old.rkey)
    {:ok, :deleted} = Ybira.delete_folder(scope, recent.rkey)

    backdate(Folder, old.id, days_ago(31))
    backdate(Folder, recent.id, days_ago(5))

    assert :ok = PurgeTrash.perform(%Oban.Job{args: %{}})

    refute Repo.get(Folder, old.id, skip_tekoa_id: true)
    assert Repo.get(Folder, recent.id, skip_tekoa_id: true)

    # Pastas não têm bytes: o expurgo de pastas não enfileira GC.
    assert Repo.all(BlobGc, skip_tekoa_id: true) == []
  end

  test "permanently purges an owner's trashed file and reclaims its quota" do
    scope = scope_fixture()
    {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("apagar", "arquivo.txt"))
    {:ok, _} = Ybira.delete_file(scope, file.rkey)

    refute hash_tombstone?(file)
    assert {:ok, purged} = Ybira.purge_trash_file(scope, file.rkey)
    assert purged.id == file.id
    refute Repo.get(YbiraFile, file.id, skip_tekoa_id: true)
    assert blob_on_disk?(file)
    assert gc_row?(file.blob_cid)
    assert hash_tombstone?(file)
    assert {:ok, :suppressed} = Ybira.file_by_hash(scope, file.hash)

    tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
    assert tekoa.storage_used_bytes == 0
  end

  test "permanently purging a trashed folder removes its subtree and queues its blobs" do
    scope = scope_fixture()
    {:ok, root} = Ybira.create_folder(scope, %{name: "raiz"})
    {:ok, child} = Ybira.create_folder(scope, %{name: "filha", parent_rkey: root.rkey})
    {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("conteudo", "arquivo.txt"), folder_rkey: child.rkey)
    {:ok, :deleted} = Ybira.delete_folder(scope, root.rkey)

    assert {:ok, %{folders: 2, files: 1}} = Ybira.purge_trash_folder(scope, root.rkey)
    refute Repo.get(Folder, root.id, skip_tekoa_id: true)
    refute Repo.get(Folder, child.id, skip_tekoa_id: true)
    refute Repo.get(YbiraFile, file.id, skip_tekoa_id: true)
    assert blob_on_disk?(file)
    assert gc_row?(file.blob_cid)

    tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
    assert tekoa.storage_used_bytes == 0
  end

  test "folder purge removes photo renditions and dependent metadata, not other data" do
    scope = scope_fixture()
    {:ok, folder} = Ybira.create_folder(scope, %{name: "fotos e documentos"})
    image_path = tmp_image_fixture(filename: "folder.jpg")

    {:ok, photo} = Ybira.upload(scope, image_path, folder_rkey: folder.rkey)
    {:ok, live_photo} = Ybira.upload(scope, image_path, filename: "outside.jpg")

    {:ok, document} =
      Ybira.upload(scope, tmp_upload_fixture("documento", "inside.txt"), folder_rkey: folder.rkey)

    assert photo.blob_cid == live_photo.blob_cid
    thumbnails = photo_thumbnails(scope, photo)
    live_thumbnails = photo_thumbnails(scope, live_photo)
    assert Enum.all?(Map.values(thumbnails), &File.exists?/1)
    assert Enum.all?(Map.values(live_thumbnails), &File.exists?/1)

    {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)

    assert {:ok, %{folders: 1, files: 2}} = Ybira.purge_trash_folder(scope, folder.rkey)

    refute Repo.get(YbiraFile, photo.id, skip_tekoa_id: true)
    refute Repo.get(YbiraFile, document.id, skip_tekoa_id: true)
    assert hash_tombstone?(photo)
    assert hash_tombstone?(document)
    refute photo_metadata_exists?(photo.id)
    assert Repo.get(YbiraFile, live_photo.id, skip_tekoa_id: true)
    assert photo_metadata_exists?(live_photo.id)
    assert Enum.all?(Map.values(thumbnails), &(not File.exists?(&1)))
    assert Enum.all?(Map.values(live_thumbnails), &File.exists?/1)
    assert blob_on_disk?(live_photo)
  end

  test "permanent purge is restricted to trashed resources owned by the caller" do
    scope = scope_fixture()
    other = ava_fixture(scope.tekoa)
    other_scope = Scope.new(other, scope.tekoa)
    {:ok, file} = Ybira.upload(scope, tmp_upload_fixture("arquivo", "arquivo.txt"))

    assert {:error, :invalid_status} = Ybira.purge_trash_file(scope, file.rkey)
    assert {:ok, _} = Ybira.delete_file(scope, file.rkey)
    assert {:error, :not_found} = Ybira.purge_trash_file(other_scope, file.rkey)
    assert {:ok, _} = Ybira.get_trashed_file(scope, file.rkey)
  end

  describe "empty_trash/1" do
    test "purges all trashed files and folders and reclaims the quota" do
      scope = scope_fixture()
      {:ok, folder} = Ybira.create_folder(scope, %{name: "velha"})
      {:ok, inside} = Ybira.upload(scope, tmp_upload_fixture("dentro", "dentro.txt"), folder_rkey: folder.rkey)
      {:ok, loose} = Ybira.upload(scope, tmp_upload_fixture("solto", "solto.txt"))
      {:ok, keep} = Ybira.upload(scope, tmp_upload_fixture("vivo", "vivo.txt"))

      {:ok, :deleted} = Ybira.delete_folder(scope, folder.rkey)
      {:ok, _} = Ybira.delete_file(scope, loose.rkey)

      assert {:ok, %{files: 2, folders: 1}} = Ybira.empty_trash(scope)

      refute Repo.get(Folder, folder.id, skip_tekoa_id: true)
      refute Repo.get(YbiraFile, inside.id, skip_tekoa_id: true)
      refute Repo.get(YbiraFile, loose.id, skip_tekoa_id: true)
      assert Repo.get(YbiraFile, keep.id, skip_tekoa_id: true)
      assert gc_row?(inside.blob_cid)
      assert gc_row?(loose.blob_cid)
      refute gc_row?(keep.blob_cid)

      tekoa = Repo.get!(Tekoa, scope.tekoa.id, skip_tekoa_id: true)
      assert tekoa.storage_used_bytes == keep.tamanho
    end

    test "does not touch another resident's trash" do
      scope = scope_fixture()
      other = ava_fixture(scope.tekoa)
      other_scope = Scope.new(other, scope.tekoa)

      {:ok, mine} = Ybira.upload(scope, tmp_upload_fixture("meu", "meu.txt"))
      {:ok, theirs} = Ybira.upload(other_scope, tmp_upload_fixture("dela", "dela.txt"))
      {:ok, other_folder} = Ybira.create_folder(other_scope, %{name: "dela"})

      {:ok, _} = Ybira.delete_file(scope, mine.rkey)
      {:ok, _} = Ybira.delete_file(other_scope, theirs.rkey)
      {:ok, :deleted} = Ybira.delete_folder(other_scope, other_folder.rkey)

      assert {:ok, %{files: 1, folders: 0}} = Ybira.empty_trash(scope)

      refute Repo.get(YbiraFile, mine.id, skip_tekoa_id: true)
      assert Repo.get(YbiraFile, theirs.id, skip_tekoa_id: true)
      assert Repo.get(Folder, other_folder.id, skip_tekoa_id: true)
    end

    test "returns zero counts when the trash is already empty" do
      scope = scope_fixture()
      {:ok, keep} = Ybira.upload(scope, tmp_upload_fixture("vivo", "vivo.txt"))

      assert {:ok, %{files: 0, folders: 0}} = Ybira.empty_trash(scope)
      assert Repo.get(YbiraFile, keep.id, skip_tekoa_id: true)
    end
  end

  defp insert_file_batches(files) do
    files
    |> Enum.chunk_every(50)
    |> insert_file_batches(0)
  end

  defp insert_file_batches([], count), do: count

  defp insert_file_batches([batch | batches], count) do
    {inserted, _} = Repo.insert_all(YbiraFile, batch)
    insert_file_batches(batches, count + inserted)
  end

  defp days_ago(n), do: DateTime.shift(DateTime.utc_now(), second: -n * @seconds_per_day)

  defp backdate(schema, id, apagado_em) do
    Repo.update_all(
      from(r in schema, where: r.id == ^id),
      [set: [apagado_em: apagado_em]],
      skip_tekoa_id: true
    )
  end

  defp gc_row?(blob_cid) do
    Repo.exists?(from(g in BlobGc, where: g.blob_cid == ^blob_cid), skip_tekoa_id: true)
  end

  defp hash_tombstone?(file) do
    Repo.exists?(
      from(t in HashTombstone,
        where: t.tekoa_id == ^file.tekoa_id and t.dono_id == ^file.dono_id and t.hash == ^file.hash
      ),
      skip_tekoa_id: true
    )
  end

  defp photo_thumbnails(scope, file) do
    {:ok, metadata} = Ybira.photo_metadata(scope, file)
    metadata["thumbnails"]
  end

  defp photo_metadata_exists?(file_id) do
    Repo.exists?(from(p in Photo, where: p.file_id == ^file_id), skip_tekoa_id: true)
  end

  defp blob_on_disk?(file) do
    case Ybira.blob_path(file) do
      {:ok, path} -> File.exists?(path)
      {:error, :not_found} -> false
    end
  end
end
