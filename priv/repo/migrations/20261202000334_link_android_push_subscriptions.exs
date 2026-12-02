defmodule Parcelio.Repo.Migrations.LinkAndroidPushSubscriptions do
  use Ecto.Migration

  def change do
    alter table(:push_subscriptions) do
      add :mobile_session_id, references(:users_tokens, on_delete: :delete_all)
    end

    create unique_index(:push_subscriptions, [:mobile_session_id])
  end
end
