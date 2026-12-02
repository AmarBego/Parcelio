defmodule Parcelio.Repo.Migrations.AddOidcSignIn do
  use Ecto.Migration

  def change do
    create table(:oidc_settings, primary_key: false) do
      add :id, :integer, primary_key: true
      add :enabled, :boolean, null: false, default: false
      add :label, :string, null: false
      add :issuer, :string, null: false
      add :client_id, :string, null: false
      add :secret_ciphertext, :text, null: false
      add :revision, :string, null: false
    end

    create table(:oidc_identities) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :issuer, :string, null: false
      add :subject, :string, null: false
    end

    create unique_index(:oidc_identities, [:issuer, :subject])
    create unique_index(:oidc_identities, [:user_id])
  end
end
