defmodule Parcelio.Repo.Migrations.RecordAssessmentProviderSelection do
  use Ecto.Migration

  def change do
    alter table(:delivery_intelligence_settings) do
      add :provider_selected, :boolean, null: false, default: false
    end

    execute(
      """
      UPDATE delivery_intelligence_settings
      SET provider_selected = 1
      WHERE provider <> 'openai' OR key_ciphertext IS NOT NULL OR consent = 1
        OR mode = 'ai' OR verified_at IS NOT NULL
      """,
      "SELECT 1"
    )
  end
end
