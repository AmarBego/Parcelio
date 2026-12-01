defmodule Parcelio.Repo.Migrations.DisconnectKeylessFirstPartyAssessmentProviders do
  use Ecto.Migration

  def change do
    execute(
      """
      UPDATE delivery_intelligence_settings
      SET provider_selected = 0,
          mode = CASE WHEN mode = 'ai' THEN 'local' ELSE mode END,
          verified_at = NULL, connection_error = NULL, retry_at = NULL,
          test_at = NULL, test_lease_until = NULL, revision = revision + 1
      WHERE provider_selected = 1
        AND ((provider = 'openai' AND key_ciphertext IS NULL)
             OR (provider = 'claude' AND claude_key_ciphertext IS NULL))
      """,
      "SELECT 1"
    )
  end
end
