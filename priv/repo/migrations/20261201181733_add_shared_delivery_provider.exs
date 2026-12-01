defmodule Parcelio.Repo.Migrations.AddSharedDeliveryProvider do
  use Ecto.Migration

  def up do
    alter table(:delivery_intelligence_settings) do
      add :consent_target, :string
      add :test_user_id, :integer
    end

    # The shared provider uses the existing Settings schema with its own source and key scope.
    execute """
    CREATE TABLE household_delivery_provider AS
    SELECT * FROM delivery_intelligence_settings WHERE 0
    """

    create unique_index(:household_delivery_provider, [:user_id])

    alter table(:household_state) do
      add :polling_mode, :string
    end

    execute """
    UPDATE household_state SET polling_mode = (
      SELECT polling_mode FROM users WHERE role = 'administrator' LIMIT 1
    )
    """

    create table(:removed_account_api_usage, primary_key: false) do
      add :kind, :string, null: false
      add :reserved_nanos, :integer, null: false
      add :cost_nanos, :integer
      add :input_tokens, :integer
      add :cached_tokens, :integer
      add :output_tokens, :integer
      add :reasoning_tokens, :integer
      add :finished_at, :utc_datetime
      add :error, :string
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:removed_account_api_usage, [:inserted_at])
    create index(:delivery_api_requests, [:inserted_at])
  end
end
