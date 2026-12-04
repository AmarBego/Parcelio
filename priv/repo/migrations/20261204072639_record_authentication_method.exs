defmodule Parcelio.Repo.Migrations.RecordAuthenticationMethod do
  use Ecto.Migration

  def change do
    alter table(:users_tokens) do
      add :auth_method, :string, null: false, default: "password"
      add :auth_acr, :string
    end
  end
end
