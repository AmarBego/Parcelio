defmodule Parcelio.Repo.Migrations.PersistAccountAppearance do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :accent_color, :string
    end
  end
end
