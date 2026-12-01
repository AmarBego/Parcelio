defmodule Parcelio.Repo.Migrations.AddDeliveryAssessmentProviders do
  use Ecto.Migration

  def change do
    alter table(:delivery_intelligence_settings) do
      add :provider, :string, null: false, default: "openai"
      add :claude_consent, :boolean, null: false, default: false
      add :compatible_consent, :boolean, null: false, default: false
      add :claude_key_ciphertext, :text
      add :compatible_key_ciphertext, :text
      add :compatible_url, :string
    end

    alter table(:delivery_api_requests) do
      add :provider, :string, null: false, default: "openai"
    end

    drop_if_exists index(:delivery_assessments, [:parcel_id, :context_hash, :period],
                     name: :delivery_assessments_current_context_index
                   )

    drop_if_exists index(:delivery_assessments, [:parcel_id, :context_hash, :period, :source])

    create unique_index(:delivery_assessments, [:parcel_id, :context_hash, :period, :source],
             where: "source <> 'local' OR outdated_at IS NULL",
             name: :delivery_assessments_current_provider_index
           )
  end
end
