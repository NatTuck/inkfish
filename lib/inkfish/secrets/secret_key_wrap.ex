defmodule Inkfish.Secrets.SecretKeyWrap do
  @moduledoc """
  A wrapped copy of the secret master key for one admin user.

  The master key is encrypted under a key-encryption key derived from the
  user's password with Argon2id. The Argon2 parameters used are stored with the
  wrap so the key can still be unwrapped if the application's Argon2
  configuration changes.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Inkfish.Users.User

  @timestamps_opts [type: :utc_datetime]

  schema "secret_key_wraps" do
    field :salt, :binary
    field :nonce, :binary
    field :ciphertext, :binary
    field :tag, :binary
    field :t_cost, :integer
    field :m_cost, :integer
    field :parallelism, :integer
    belongs_to :user, User

    timestamps()
  end

  def parent(), do: :user

  @doc false
  def changeset(wrap, attrs) do
    wrap
    |> cast(attrs, [
      :salt,
      :nonce,
      :ciphertext,
      :tag,
      :t_cost,
      :m_cost,
      :parallelism
    ])
    |> validate_required([
      :user_id,
      :salt,
      :nonce,
      :ciphertext,
      :tag,
      :t_cost,
      :m_cost,
      :parallelism
    ])
    |> unique_constraint(:user_id)
    |> foreign_key_constraint(:user_id)
  end

  @doc """
  Builds a changeset for a wrap owned by `user`. `user_id` is set explicitly
  rather than cast, per the project's Ecto conventions.
  """
  def owned_changeset(user_id, attrs) when is_integer(user_id) do
    %__MODULE__{user_id: user_id}
    |> changeset(attrs)
  end
end
