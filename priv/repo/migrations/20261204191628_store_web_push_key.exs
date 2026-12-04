defmodule Parcelio.Repo.Migrations.StoreWebPushKey do
  use Ecto.Migration

  def change do
    create table(:web_push_keys) do
      add :public_key, :string, null: false
      add :sealed_key, :text, null: false
    end
  end
end
