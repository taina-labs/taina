defmodule Taina.RepoTest do
  use Taina.DataCase, async: true

  import Taina.Fixtures

  alias Ypy.Maraca.Tekoa
  alias Ypy.Ybira.File

  describe "with_system_read/1" do
    test "runs a read outside the Tekoa context" do
      tekoa = tekoa_fixture()

      assert {:ok, %Tekoa{id: id}} =
               Repo.with_system_read(fn ->
                 {:ok, Repo.get!(Tekoa, tekoa.id, skip_tekoa_id: true)}
               end)

      assert id == tekoa.id
    end

    test "raises when nested inside with_tekoa/2" do
      tekoa = tekoa_fixture()

      assert_raise RuntimeError, ~r/with_system_read\/1.*with_tekoa\/2/, fn ->
        Repo.with_tekoa(tekoa.public_id, fn ->
          Repo.with_system_read(fn -> {:ok, :system_read} end)
        end)
      end
    end
  end

  describe "with_tekoa_read/2" do
    test "enables the Tekoa guard only for the callback" do
      tekoa = tekoa_fixture()

      assert {:ok, []} =
               Repo.with_tekoa_read(tekoa.public_id, fn ->
                 {:ok, Repo.all(File)}
               end)

      assert_raise RuntimeError, ~r/fora do contexto de Tekoa/, fn ->
        Repo.all(File)
      end
    end
  end

  describe "with_scope_read/2" do
    test "delegates to the Tekoa in the scope and restores the guard" do
      scope = scope_fixture()

      assert {:ok, []} =
               Repo.with_scope_read(scope, fn ->
                 {:ok, Repo.all(File)}
               end)

      assert_raise RuntimeError, ~r/fora do contexto de Tekoa/, fn ->
        Repo.all(File)
      end
    end
  end
end
