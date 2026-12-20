# credo:disable-for-next-line OptimumCredo.Check.Readability.TestPathMismatch
defmodule TainaWeb.FileZipTest do
  use TainaWeb.ConnCase, async: true

  import Taina.Fixtures

  alias Taina.Repo
  alias Taina.Scope
  alias Taina.Ybira
  alias Ypy.Ybira.File
  alias Ypy.Ybira.Folder

  setup do
    tekoa = tekoa_fixture()
    owner = active_ava_fixture(tekoa)
    other = active_ava_fixture(tekoa)

    %{
      tekoa: tekoa,
      owner: owner,
      other: other,
      owner_scope: Scope.new(owner, tekoa),
      other_scope: Scope.new(other, tekoa)
    }
  end

  describe "GET /files/folder/:rkey/zip" do
    test "inclui a pasta e as subpastas com caminhos relativos", %{
      conn: conn,
      owner: owner,
      owner_scope: owner_scope
    } do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Atas"})
      {:ok, child} = Ybira.create_folder(owner_scope, %{name: "2026", parent_rkey: folder.rkey})

      {:ok, _root} =
        Ybira.upload(owner_scope, tmp_upload_fixture("raiz", "raiz.txt"), folder_rkey: folder.rkey)

      {:ok, _child} =
        Ybira.upload(owner_scope, tmp_upload_fixture("filha", "filha.txt"), folder_rkey: child.rkey)

      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{folder.rkey}/zip")

      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["application/zip"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]

      assert get_resp_header(conn, "content-disposition") == [
               ~S(attachment; filename="Atas.zip"; filename*=UTF-8''Atas.zip)
             ]

      assert zip_files(conn) == %{
               "raiz.txt" => "raiz",
               "2026/filha.txt" => "filha"
             }
    end

    test "sem sessão redireciona para o login", %{conn: conn, owner_scope: owner_scope} do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Atas"})

      conn = get(conn, ~p"/files/folder/#{folder.rkey}/zip")
      assert redirected_to(conn, 302) == "/login"
    end

    test "a casa de outra pessoa responde 403", %{
      conn: conn,
      owner: owner,
      other_scope: other_scope
    } do
      {:ok, folder} = Ybira.create_folder(other_scope, %{name: "Privada"})

      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{folder.rkey}/zip")
      assert conn.status == 403
    end

    test "pasta pública exclui arquivo e subpasta privados de outra pessoa", %{
      conn: conn,
      tekoa: tekoa,
      owner: owner,
      other: other,
      owner_scope: owner_scope
    } do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Comum"})

      {:ok, _public} =
        Ybira.upload(owner_scope, tmp_upload_fixture("publico", "publico.txt"), folder_rkey: folder.rkey)

      {:ok, _} = Ybira.publicar_folder(owner_scope, folder.rkey)

      other_scope = Scope.new(other, tekoa)

      private_folder =
        insert_folder!(other_scope, %{
          nome: "Particular",
          parent_id: folder.id,
          zona: :casa
        })

      insert_files!(other_scope, private_folder, [%{nome: "particular.txt", tamanho: 10}])
      insert_files!(other_scope, folder, [%{nome: "segredo.txt", tamanho: 10}])

      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{folder.rkey}/zip")
      files = zip_files(conn)

      assert files == %{"publico.txt" => "publico"}
      refute Map.has_key?(files, "Particular/particular.txt")
      refute Map.has_key?(files, "segredo.txt")
    end

    test "arquivo na lixeira fica fora do pacote", %{
      conn: conn,
      owner: owner,
      owner_scope: owner_scope
    } do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Atas"})

      {:ok, _keep} =
        Ybira.upload(owner_scope, tmp_upload_fixture("fica", "fica.txt"), folder_rkey: folder.rkey)

      {:ok, trash} =
        Ybira.upload(owner_scope, tmp_upload_fixture("sai", "sai.txt"), folder_rkey: folder.rkey)

      {:ok, _} = Ybira.delete_file(owner_scope, trash.rkey)

      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{folder.rkey}/zip")

      assert zip_files(conn) == %{"fica.txt" => "fica"}
    end

    test "pasta vazia responde 422", %{conn: conn, owner: owner, owner_scope: owner_scope} do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Vazia"})

      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{folder.rkey}/zip")

      assert conn.status == 422
      assert response(conn, 422) == "Esta pasta não tem arquivos para baixar."
    end

    # O modo single-tekoa impede criar outra Tekoa no teste; um rkey fora do
    # escopo da Tekoa em uso produz a mesma resposta sem revelar a existencia.
    test "pasta de outra comunidade responde 404", %{conn: conn, owner: owner} do
      rkey = "folder-rkey-outra-#{System.unique_integer([:positive])}"
      conn = conn |> log_in(owner) |> get(~p"/files/folder/#{rkey}/zip")
      assert conn.status == 404
    end
  end

  describe "POST /files/batch-download" do
    test "mistura arquivos e pasta, prefixando os arquivos da pasta", %{
      conn: conn,
      owner: owner,
      owner_scope: owner_scope
    } do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Atas"})
      {:ok, loose} = Ybira.upload(owner_scope, tmp_upload_fixture("solto", "solto.txt"))

      {:ok, _inside} =
        Ybira.upload(owner_scope, tmp_upload_fixture("ata", "ata.txt"), folder_rkey: folder.rkey)

      conn = post_batch(conn, owner, %{"files" => [loose.rkey], "folders" => [folder.rkey]})

      assert conn.status == 200

      assert get_resp_header(conn, "content-disposition") == [
               ~S(attachment; filename="arquivos.zip"; filename*=UTF-8''arquivos.zip)
             ]

      assert zip_files(conn) == %{
               "solto.txt" => "solto",
               "Atas/ata.txt" => "ata"
             }
    end

    test "resolve nomes repetidos sem sobrescrever", %{
      conn: conn,
      owner: owner,
      owner_scope: owner_scope
    } do
      {:ok, first} = Ybira.upload(owner_scope, tmp_upload_fixture("primeira", "nota.txt"))
      {:ok, second} = Ybira.upload(owner_scope, tmp_upload_fixture("segunda", "nota.txt"))

      conn = post_batch(conn, owner, %{"files" => [first.rkey, second.rkey]})
      files = zip_files(conn)

      assert files |> Map.keys() |> Enum.sort() == ["nota (2).txt", "nota.txt"]
      assert files |> Map.values() |> Enum.sort() == ["primeira", "segunda"]
    end

    test "arquivo privado de outra pessoa responde 403", %{
      conn: conn,
      owner: owner,
      other_scope: other_scope
    } do
      {:ok, private} = Ybira.upload(other_scope, tmp_upload_fixture("segredo", "segredo.txt"))

      conn = post_batch(conn, owner, %{"files" => [private.rkey]})
      assert conn.status == 403
    end

    test "seleção vazia responde 422", %{conn: conn, owner: owner} do
      conn = post_batch(conn, owner, %{})

      assert conn.status == 422
      assert response(conn, 422) == "Nenhum arquivo selecionado para baixar."
    end

    test "sem sessão redireciona para o login", %{conn: conn} do
      conn =
        conn
        |> put_private(:plug_skip_csrf_protection, true)
        |> post(~p"/files/batch-download", %{})

      assert redirected_to(conn, 302) == "/login"
    end
  end

  describe "collect_folder_zip_entries/2" do
    test "recusa mais de 200 arquivos", %{owner_scope: owner_scope} do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Muitos"})

      files =
        for n <- 1..201 do
          %{nome: "arquivo#{n}.txt", tamanho: 1}
        end

      insert_files!(owner_scope, folder, files)

      assert {:error, :too_many_files} = Ybira.collect_folder_zip_entries(owner_scope, folder.rkey)
    end

    test "recusa um pacote maior que 1 GB", %{owner_scope: owner_scope} do
      {:ok, folder} = Ybira.create_folder(owner_scope, %{name: "Grande"})

      insert_files!(owner_scope, folder, [%{nome: "grande.bin", tamanho: 1_073_741_825}])

      assert {:error, :too_large} = Ybira.collect_folder_zip_entries(owner_scope, folder.rkey)
    end
  end

  defp post_batch(conn, ava, params) do
    conn
    |> log_in(ava)
    |> put_private(:plug_skip_csrf_protection, true)
    |> post(~p"/files/batch-download", params)
  end

  defp zip_files(conn) do
    {:ok, files} = :zip.extract(response(conn, 200), [:memory])
    Map.new(files, fn {name, contents} -> {List.to_string(name), contents} end)
  end

  defp insert_folder!(scope, attrs) do
    n = System.unique_integer([:positive])

    {:ok, folder} =
      Repo.with_scope(scope, fn ->
        %Folder{}
        |> Folder.changeset(%{
          cid: "folder-cid-#{n}",
          dono_id: Map.get(attrs, :dono_id, scope.ava.id),
          nome: Map.fetch!(attrs, :nome),
          parent_id: Map.get(attrs, :parent_id),
          rkey: "folder-rkey-#{n}",
          tekoa_id: scope.tekoa.id,
          zona: Map.get(attrs, :zona, :casa)
        })
        |> Repo.insert()
      end)

    folder
  end

  defp insert_files!(scope, folder, files) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    rows =
      Enum.map(files, fn attrs ->
        n = System.unique_integer([:positive])

        %{
          blob_cid: "blob-#{n}",
          cid: "file-cid-#{n}",
          dono_id: Map.get(attrs, :dono_id, scope.ava.id),
          folder_id: folder && folder.id,
          hash: "hash-#{n}",
          inserted_at: now,
          mime: Map.get(attrs, :mime, "text/plain"),
          nome: Map.fetch!(attrs, :nome),
          rkey: "file-rkey-#{n}",
          tamanho: Map.fetch!(attrs, :tamanho),
          tekoa_id: scope.tekoa.id,
          updated_at: now,
          zona: Map.get(attrs, :zona, :casa)
        }
      end)

    {:ok, :inserted} =
      Repo.with_scope(scope, fn ->
        {_count, _} = Repo.insert_all(File, rows)
        {:ok, :inserted}
      end)

    :ok
  end
end
