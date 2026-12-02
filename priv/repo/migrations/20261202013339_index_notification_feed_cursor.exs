defmodule Parcelio.Repo.Migrations.IndexNotificationFeedCursor do
  use Ecto.Migration

  def change do
    create index(:notifications, [:user_id, :id])
  end
end
