defmodule Taina.Maraca.ConviteTest do
  use ExUnit.Case, async: true

  alias Taina.Maraca.Convite

  describe "creation_changeset/2" do
    test "usa o teto padrao e aceita os limites minimo e maximo" do
      assert Convite.default_max_uses() == 5
      assert Convite.min_uses() == 2
      assert Convite.max_uses() == 30

      assert %{valid?: true} = Convite.creation_changeset(base_convite(), %{max_uses: 2})
      assert %{valid?: true} = Convite.creation_changeset(base_convite(), %{max_uses: 30})
      assert %{valid?: true} = Convite.creation_changeset(base_convite(), %{max_uses: 5})
    end

    test "normaliza o rotulo removendo espacos nas pontas" do
      changeset = Convite.creation_changeset(base_convite(), %{label: "  Turma da horta  ", max_uses: 5})

      assert changeset.valid?
      assert changeset.changes.label == "Turma da horta"
    end

    test "rotulo em branco vira nulo" do
      changeset = Convite.creation_changeset(base_convite(), %{label: "   ", max_uses: 5})

      assert changeset.valid?
      assert is_nil(Ecto.Changeset.get_field(changeset, :label))
    end

    test "recusa usos abaixo do minimo" do
      changeset = Convite.creation_changeset(base_convite(), %{max_uses: 1})

      refute changeset.valid?
      assert errors_on(changeset).max_uses
    end

    test "recusa usos acima do maximo" do
      changeset = Convite.creation_changeset(base_convite(), %{max_uses: 31})

      refute changeset.valid?
      assert errors_on(changeset).max_uses
    end

    test "recusa rotulo acima do limite" do
      changeset =
        Convite.creation_changeset(base_convite(), %{
          label: String.duplicate("a", Convite.max_label_length() + 1),
          max_uses: 5
        })

      refute changeset.valid?
      assert errors_on(changeset).label
    end

    test "exige os campos programaticos obrigatorios" do
      changeset = Convite.creation_changeset(%Convite{}, %{max_uses: 5})

      refute changeset.valid?

      errors = errors_on(changeset)
      assert errors.expires_at
      assert errors.invited_by_id
      assert errors.tekoa_id
      assert errors.token_hash
    end
  end

  describe "active?/2" do
    @describetag error_path_exemption: "Os testes negativos usam pt-BR (revogado, expirado, esgotado)."

    test "convite valido segue utilizavel" do
      now = DateTime.utc_now()

      assert Convite.active?(base_convite(%{expires_at: DateTime.shift(now, hour: 1)}), now)
    end

    test "convite revogado e invalido" do
      now = DateTime.utc_now()

      convite =
        base_convite(%{
          expires_at: DateTime.shift(now, hour: 1),
          revoked_at: now
        })

      refute Convite.active?(convite, now)
    end

    test "convite expirado no instante limite e invalido" do
      now = DateTime.utc_now()
      convite = base_convite(%{expires_at: now})

      refute Convite.active?(convite, now)
    end

    test "convite esgotado e invalido" do
      now = DateTime.utc_now()

      convite =
        base_convite(%{
          expires_at: DateTime.shift(now, hour: 1),
          max_uses: 2,
          uses_count: 2
        })

      refute Convite.active?(convite, now)
    end
  end

  defp base_convite(attrs \\ %{}) do
    struct(
      %Convite{
        expires_at: DateTime.shift(DateTime.utc_now(), hour: 1),
        invited_by_id: 1,
        max_uses: 5,
        papel: :morador,
        tekoa_id: 1,
        token_hash: "hash-do-token",
        uses_count: 0
      },
      attrs
    )
  end

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
