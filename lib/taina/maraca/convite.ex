defmodule Taina.Maraca.Convite do
  @moduledoc """
  The collective invite (multi-use): a hashed token with a bounded use count.

  Only the SHA-256 hash of the raw token is stored. The role is fixed to
  `:morador` and the number of uses is bounded between 2 and 30.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Ypy.Maraca.Ava
  alias Ypy.Maraca.Tekoa
  alias Ypy.PublicId

  @default_max_uses 5
  @max_label_length 60
  @max_uses 30
  @min_uses 2

  @type t :: %__MODULE__{
          id: integer() | nil,
          expires_at: DateTime.t() | nil,
          invited_by_id: integer() | nil,
          label: String.t() | nil,
          max_uses: integer() | nil,
          papel: :morador,
          public_id: String.t() | nil,
          revoked_at: DateTime.t() | nil,
          tekoa_id: integer() | nil,
          token_hash: String.t() | nil,
          uses_count: integer() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "maraca_convites" do
    field :expires_at, :utc_datetime
    belongs_to :invited_by, Ava
    field :label, :string
    field :max_uses, :integer
    field :papel, Ecto.Enum, values: [:morador], default: :morador
    # credo:disable-for-next-line OptimumCredo.Check.Warning.RequiredFieldConsistency
    field :public_id, PublicId, autogenerate: true
    field :revoked_at, :utc_datetime
    belongs_to :tekoa, Tekoa
    field :token_hash, :string
    field :uses_count, :integer, default: 0

    timestamps(type: :utc_datetime)
  end

  @doc "O teto padrao de usos de um convite coletivo."
  def default_max_uses, do: @default_max_uses

  @doc "O tamanho maximo do rotulo do convite."
  def max_label_length, do: @max_label_length

  @doc "O numero maximo de usos de um convite coletivo."
  def max_uses, do: @max_uses

  @doc "O numero minimo de usos de um convite coletivo."
  def min_uses, do: @min_uses

  @doc """
  O changeset de criacao de um convite coletivo. O papel, a Tekoa, quem
  convidou e o hash do token entram programaticamente; do input so entram o
  rotulo e o limite de usos.
  """
  def creation_changeset(convite, attrs) do
    convite
    |> cast(attrs, [:label, :max_uses])
    |> update_change(:label, &normalize_label/1)
    |> validate_length(:label, max: @max_label_length)
    |> validate_required([:expires_at, :invited_by_id, :max_uses, :papel, :tekoa_id, :token_hash])
    |> validate_inclusion(:papel, [:morador])
    |> validate_number(:max_uses, greater_than_or_equal_to: @min_uses, less_than_or_equal_to: @max_uses)
    |> unique_constraint(:public_id)
    |> unique_constraint(:token_hash)
  end

  @doc "Um convite revogado nao aceita mais ninguem."
  def revoked?(%__MODULE__{revoked_at: nil}), do: false
  def revoked?(%__MODULE__{}), do: true

  @doc "Um convite expira no instante `expires_at` ou depois dele."
  def expired?(%__MODULE__{expires_at: expires_at}, now \\ DateTime.utc_now()),
    do: DateTime.compare(now, expires_at) != :lt

  @doc "Um convite esgotado ja atingiu o teto de usos."
  def exhausted?(%__MODULE__{max_uses: max_uses, uses_count: uses_count}), do: uses_count >= max_uses

  @doc "Um convite ativo nao foi revogado, nao expirou e ainda tem usos."
  def active?(%__MODULE__{} = convite, now \\ DateTime.utc_now()) do
    not revoked?(convite) and not expired?(convite, now) and not exhausted?(convite)
  end

  defp normalize_label(nil), do: nil

  defp normalize_label(label) when is_binary(label) do
    case String.trim(label) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
