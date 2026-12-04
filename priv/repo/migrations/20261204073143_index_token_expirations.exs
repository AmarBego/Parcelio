defmodule Parcelio.Repo.Migrations.IndexTokenExpirations do
  use Ecto.Migration

  def change do
    create index(:users_tokens, [:context, :inserted_at])
    create index(:users_tokens, [:context, :family_started_at])
  end
end
