defmodule Parcelio.Repo.Migrations.LinkAccessIdentities do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :access_issuer, :string
      add :access_subject, :string
    end

    create unique_index(:users, [:access_issuer, :access_subject],
             name: :users_access_identity_index
           )
  end
end
