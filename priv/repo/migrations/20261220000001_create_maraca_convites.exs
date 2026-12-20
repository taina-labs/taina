defmodule Taina.Repo.Migrations.CreateMaracaConvites do
  @moduledoc """
  Collective (multi-use) invites: one link can be accepted up to a bounded
  number of times. Only the SHA-256 hash of the raw token is stored, the role
  is fixed to "morador" and the use bound is 2..30.
  """

  use Ecto.Migration

  def change do
    create table(:maraca_convites) do
      add :public_id, :text, null: false
      add :token_hash, :text, null: false
      add :tekoa_id, references(:maraca_tekoas, on_delete: :delete_all), null: false
      add :invited_by_id, references(:maraca_avas, on_delete: :delete_all), null: false
      add :papel, :text, null: false, default: "morador"
      add :label, :text
      add :max_uses, :integer, null: false
      add :uses_count, :integer, null: false, default: 0
      add :expires_at, :utc_datetime, null: false
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:maraca_convites, [:public_id])
    create unique_index(:maraca_convites, [:token_hash])
    create index(:maraca_convites, [:tekoa_id])
    create index(:maraca_convites, [:invited_by_id])

    create constraint(:maraca_convites, :maraca_convites_max_uses_range,
             check: "max_uses >= 2 AND max_uses <= 30"
           )

    create constraint(:maraca_convites, :maraca_convites_uses_count_range,
             check: "uses_count >= 0 AND uses_count <= max_uses"
           )
  end
end
