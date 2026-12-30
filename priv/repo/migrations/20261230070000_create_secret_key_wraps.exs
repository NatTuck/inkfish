defmodule Inkfish.Repo.Migrations.CreateSecretKeyWraps do
  use Ecto.Migration

  def change do
    create table(:secret_key_wraps) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :salt, :binary, null: false
      add :nonce, :binary, null: false
      add :ciphertext, :binary, null: false
      add :tag, :binary, null: false
      add :t_cost, :integer, null: false
      add :m_cost, :integer, null: false
      add :parallelism, :integer, null: false

      timestamps()
    end

    create unique_index(:secret_key_wraps, [:user_id])
  end
end
