defmodule Taina.Maraca.InvitesTest do
  use Taina.DataCase, async: true

  import Taina.Fixtures

  alias Taina.Maraca
  alias Taina.Maraca.Convite
  alias Taina.Scope
  alias Ypy.Maraca.Ava
  alias Ypy.Mural.Store, as: MuralStore
  alias Ypy.PublicId

  describe "create_group_invite/3" do
    test "zelador cria com os usos padrao e o papel fixo" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)

      assert {:ok, %{convite: convite, token: token}} = Maraca.create_group_invite(zelador, tekoa)

      assert convite.max_uses == 5
      assert convite.papel == :morador
      assert convite.invited_by_id == zelador.id
      assert convite.tekoa_id == tekoa.id
      assert byte_size(token) > 0
      assert byte_size(convite.public_id) > 0
      assert DateTime.after?(convite.expires_at, DateTime.utc_now())
    end

    test "aceita usos e rotulo personalizados" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)

      assert {:ok, %{convite: convite}} =
               Maraca.create_group_invite(zelador, tekoa, max_uses: 12, label: "  Turma  ")

      assert convite.max_uses == 12
      assert convite.label == "Turma"
      assert convite.papel == :morador
    end

    test "morador nao cria" do
      tekoa = tekoa_fixture()
      morador = active_ava_fixture(tekoa)

      assert {:error, :not_zelador} = Maraca.create_group_invite(morador, tekoa)
    end

    test "limite invalido nao cria nem registra no mural" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)

      assert {:error, changeset} = Maraca.create_group_invite(zelador, tekoa, max_uses: 1)
      assert errors_on(changeset).max_uses
      assert {:ok, []} = chain(tekoa)
    end

    test "registro interno nao aparece no mural publico" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)

      assert {:ok, %{convite: convite}} =
               Maraca.create_group_invite(zelador, tekoa, max_uses: 7)

      assert {:ok, chain} = chain(tekoa)
      event = Enum.find(chain, &(&1.tipo == "invite_created"))
      assert event.payload["max_uses"] == 7
      assert event.payload["role"] == "morador"
      assert event.payload["actor"] == zelador.public_id

      assert {:ok, %{events: events}} = Maraca.list_events(scope)
      refute Enum.any?(events, &(&1.tipo == "invite_created"))
      assert convite.papel == :morador
    end
  end

  describe "accept_invite/2" do
    test "aceita varias pessoas ate o teto, todas como moradoras" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)
      {_convite, token} = create_invite(tekoa, zelador, max_uses: 3)

      accepted =
        for n <- 1..3 do
          assert {:ok, %Ava{} = ava} = accept(token, n)
          ava
        end

      assert Enum.all?(accepted, &(&1.papel == :morador))
      assert Enum.all?(accepted, &(&1.invited_by_id == zelador.id))
      assert Enum.all?(accepted, &(&1.deactivated_at == nil))
      assert Enum.all?(accepted, &(&1.activated_at != nil))

      assert {:ok, %{events: events}} = Maraca.list_events(scope)
      assert Enum.count(events, &(&1.tipo == "invite_accepted")) == 3
    end

    test "recusa depois do teto" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      {_convite, token} = create_invite(tekoa, zelador, max_uses: 2)

      assert {:ok, %Ava{}} = accept(token, 1)
      assert {:ok, %Ava{}} = accept(token, 2)
      assert {:error, :invalid_token} = accept(token, 3)
    end

    test "changeset invalido nao consome uso" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      _tomado = active_ava_fixture(tekoa, %{username: "tomado"})
      {convite, token} = create_invite(tekoa, zelador, max_uses: 2)

      assert {:error, changeset} = accept(token, %{"username" => "tomado"})
      assert errors_on(changeset).username

      assert {:error, changeset} = accept(token, %{"password" => "curta"})
      assert errors_on(changeset).password

      assert {:ok, %Ava{}} = accept(token, 1)
      assert {:ok, %Ava{}} = accept(token, 2)
      assert {:error, :invalid_token} = accept(token, 3)

      assert {:ok, %Convite{uses_count: 2}} = reload_convite(tekoa, convite)
    end

    test "convite expirado nao aceita, membros ja aceitos seguem ativos" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      {convite, token} = create_invite(tekoa, zelador, max_uses: 3)

      assert {:ok, %Ava{} = first} = accept(token, 1)
      expire(tekoa, convite)

      assert {:error, :invalid_token} = accept(token, 2)
      assert {:ok, %Ava{activated_at: activated_at, deactivated_at: nil}} = reload_ava(tekoa, first)
      assert %DateTime{} = activated_at
    end

    test "convite revogado nao aceita, membros ja aceitos seguem ativos" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)
      {convite, token} = create_invite(tekoa, zelador, max_uses: 3)

      assert {:ok, %Ava{} = first} = accept(token, 1)
      assert {:ok, %Convite{}} = Maraca.revoke_group_invite(scope, convite.public_id)

      assert {:error, :invalid_token} = accept(token, 2)
      assert {:ok, %Ava{activated_at: activated_at, deactivated_at: nil}} = reload_ava(tekoa, first)
      assert %DateTime{} = activated_at
    end
  end

  describe "invite_status/1" do
    test "convite coletivo ativo e valido" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      {_convite, token} = create_invite(tekoa, zelador, max_uses: 2)

      assert :ok = Maraca.invite_status(token)
    end

    test "convite esgotado e invalido" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      {_convite, token} = create_invite(tekoa, zelador, max_uses: 2)

      assert {:ok, %Ava{}} = accept(token, 1)
      assert {:ok, %Ava{}} = accept(token, 2)
      assert :invalid = Maraca.invite_status(token)
    end

    test "convite expirado e invalido" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      {convite, token} = create_invite(tekoa, zelador, max_uses: 2)
      expire(tekoa, convite)

      assert :invalid = Maraca.invite_status(token)
    end

    test "convite revogado e invalido" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)
      {convite, token} = create_invite(tekoa, zelador, max_uses: 2)

      assert {:ok, %Convite{}} = Maraca.revoke_group_invite(scope, convite.public_id)
      assert :invalid = Maraca.invite_status(token)
    end

    test "token desconhecido e invalido" do
      assert :invalid = Maraca.invite_status("token-que-nao-existe")
    end
  end

  describe "list_group_invites/1" do
    test "lista os convites nao revogados, do mais novo para o mais antigo" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)

      {expired, _token} = create_invite(tekoa, zelador, max_uses: 2)
      {exhausted, _token} = create_invite(tekoa, zelador, max_uses: 2)
      {active, _token} = create_invite(tekoa, zelador, max_uses: 2)
      {revoked, _token} = create_invite(tekoa, zelador, max_uses: 2)

      expire(tekoa, expired)
      exhaust(tekoa, exhausted)
      assert {:ok, %Convite{}} = Maraca.revoke_group_invite(scope, revoked.public_id)

      assert {:ok, convites} = Maraca.list_group_invites(scope)
      assert Enum.map(convites, & &1.id) == [active.id, exhausted.id, expired.id]
      refute Enum.any?(convites, &(&1.id == revoked.id))
    end

    test "morador nao lista" do
      tekoa = tekoa_fixture()
      morador = active_ava_fixture(tekoa)

      assert {:error, :unauthorized} = Maraca.list_group_invites(Scope.new(morador, tekoa))
    end
  end

  describe "revoke_group_invite/2" do
    test "zelador revoga e o evento fica so na cadeia interna" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)
      {convite, _token} = create_invite(tekoa, zelador, max_uses: 6)

      assert {:ok, %Convite{} = revoked} = Maraca.revoke_group_invite(scope, convite.public_id)
      assert %DateTime{} = revoked.revoked_at

      assert {:ok, chain} = chain(tekoa)
      event = Enum.find(chain, &(&1.tipo == "invite_revoked"))
      assert event.payload["max_uses"] == 6
      assert event.payload["role"] == "morador"

      assert {:ok, %{events: events}} = Maraca.list_events(scope)
      refute Enum.any?(events, &(&1.tipo == "invite_revoked"))
    end

    test "revogar de novo e idempotente e nao duplica o evento" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)
      {convite, _token} = create_invite(tekoa, zelador, max_uses: 4)

      assert {:ok, %Convite{revoked_at: first_revoked_at}} =
               Maraca.revoke_group_invite(scope, convite.public_id)

      assert {:ok, %Convite{revoked_at: second_revoked_at}} =
               Maraca.revoke_group_invite(scope, convite.public_id)

      assert first_revoked_at == second_revoked_at

      assert {:ok, chain} = chain(tekoa)
      assert Enum.count(chain, &(&1.tipo == "invite_revoked")) == 1
    end

    test "morador nao revoga" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      morador = active_ava_fixture(tekoa)
      {convite, _token} = create_invite(tekoa, zelador, max_uses: 2)

      assert {:error, :unauthorized} =
               Maraca.revoke_group_invite(Scope.new(morador, tekoa), convite.public_id)
    end

    test "convite desconhecido nao revoga" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)

      assert {:error, :not_found} = Maraca.revoke_group_invite(scope, PublicId.generate())
    end

    test "id malformado nao revoga" do
      tekoa = tekoa_fixture()
      zelador = zelador_fixture(tekoa)
      scope = Scope.new(zelador, tekoa)

      assert {:error, :not_found} = Maraca.revoke_group_invite(scope, "curto")
    end
  end

  defp create_invite(tekoa, zelador, opts) do
    {:ok, %{convite: convite, token: token}} = Maraca.create_group_invite(zelador, tekoa, opts)
    {convite, token}
  end

  defp accept(token, n) when is_integer(n) do
    n = System.unique_integer([:positive])

    accept(token, %{
      "username" => "novo#{n}",
      "display_name" => "Novo #{n}",
      "password" => "senhasegura123"
    })
  end

  defp accept(token, attrs) do
    Maraca.accept_invite(
      token,
      Map.merge(
        %{
          "username" => "novo#{System.unique_integer([:positive])}",
          "display_name" => "Novo morador",
          "password" => "senhasegura123"
        },
        attrs
      )
    )
  end

  defp expire(tekoa, convite) do
    expires_at =
      DateTime.utc_now()
      |> DateTime.shift(minute: -1)
      |> DateTime.truncate(:second)

    update_convite(tekoa, convite, %{expires_at: expires_at})
  end

  defp exhaust(tekoa, convite) do
    update_convite(tekoa, convite, %{uses_count: convite.max_uses})
  end

  defp update_convite(tekoa, convite, attrs) do
    {:ok, updated} =
      Repo.with_tekoa(tekoa.public_id, fn ->
        convite
        |> Ecto.Changeset.change(attrs)
        |> Repo.update()
      end)

    updated
  end

  defp reload_convite(tekoa, %Convite{id: id}) do
    Repo.with_tekoa(tekoa.public_id, fn -> {:ok, Repo.get(Convite, id)} end)
  end

  defp reload_ava(tekoa, %Ava{id: id}) do
    Repo.with_tekoa(tekoa.public_id, fn -> {:ok, Repo.get(Ava, id)} end)
  end

  defp chain(tekoa) do
    Repo.with_tekoa(tekoa.public_id, fn -> {:ok, MuralStore.cadeia(Repo, tekoa.id)} end)
  end
end
