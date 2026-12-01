defmodule Parcelio.Repo.Migrations.AddDeliveryIntelligence do
  use Ecto.Migration

  def change do
    create table(:delivery_intelligence_settings, primary_key: false) do
      add :user_id, references(:users, on_delete: :delete_all), primary_key: true
      add :mode, :string, null: false, default: "disabled"
      add :key_ciphertext, :text
      add :model, :string, null: false, default: "gpt-6-luna"
      add :effort, :string, null: false, default: "low"
      add :consent, :boolean, null: false, default: false
      add :timezone, :string, null: false, default: "Europe/Zurich"
      add :morning_enabled, :boolean, null: false, default: true
      add :evening_enabled, :boolean, null: false, default: true
      add :morning_time, :time, null: false, default: "07:00:00"
      add :evening_time, :time, null: false, default: "23:00:00"
      add :daily_limit, :integer, null: false, default: 50
      add :monthly_limit, :decimal, null: false, default: 1
      add :max_input_bytes, :integer, null: false, default: 8_192
      add :max_output_tokens, :integer, null: false, default: 768
      add :input_price, :decimal
      add :cached_price, :decimal
      add :output_price, :decimal
      add :manual_enabled, :boolean, null: false, default: true
      add :revision, :integer, null: false, default: 0
      add :schedule_since, :utc_datetime
      add :verified_at, :utc_datetime
      add :connection_error, :string
      add :test_at, :utc_datetime
      add :test_lease_until, :utc_datetime
      add :retry_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create table(:delivery_assessment_jobs, primary_key: false) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), primary_key: true
      add :run_at, :utc_datetime
      add :dirty, :boolean, null: false, default: true
      add :manual_at, :utc_datetime
      add :manual_last_at, :utc_datetime
      add :last_slot, :string
      add :last_slot_at, :utc_datetime
      add :trigger, :string
      add :period, :string
      add :attempts, :integer, null: false, default: 0
      add :refresh_wait_at, :utc_datetime
      add :lease_token, :binary
      add :lease_until, :utc_datetime
      add :last_error, :string
    end

    create index(:delivery_assessment_jobs, [:run_at])

    create table(:delivery_api_requests) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :model, :string, null: false
      add :effort, :string, null: false
      add :pricing, :map, null: false
      add :reserved_nanos, :integer, null: false
      add :cost_nanos, :integer
      add :input_tokens, :integer
      add :cached_tokens, :integer
      add :output_tokens, :integer
      add :reasoning_tokens, :integer
      add :response_id, :string
      add :error, :string
      add :finished_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:delivery_api_requests, [:user_id, :inserted_at])

    create table(:delivery_assessments) do
      add :parcel_id, references(:parcels, on_delete: :delete_all), null: false
      add :snapshot_id, references(:tracking_snapshots, on_delete: :nilify_all)
      add :request_id, references(:delivery_api_requests, on_delete: :nilify_all)
      add :trigger, :string, null: false
      add :source, :string, null: false
      add :verdict, :string, null: false
      add :reason_codes, :map, null: false
      add :summary, :text, null: false
      add :explanation, :text, null: false
      add :estimate, :map
      add :context, :map, null: false
      add :context_hash, :string, null: false
      add :period, :string, null: false
      add :version, :string, null: false
      add :fresh_until, :utc_datetime
      add :outdated_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:delivery_assessments, [:parcel_id, :id])
    create unique_index(:delivery_assessments, [:parcel_id, :context_hash, :period, :source])

    drop unique_index(:notifications, [:snapshot_id])

    alter table(:notifications) do
      add :assessment_id, references(:delivery_assessments, on_delete: :delete_all)
      add :assessment_key, :string
    end

    create unique_index(:notifications, [:snapshot_id],
             where: "assessment_id IS NULL",
             name: :notifications_tracking_snapshot_index
           )

    create unique_index(:notifications, [:parcel_id, :assessment_key],
             where: "assessment_key IS NOT NULL"
           )
  end
end
