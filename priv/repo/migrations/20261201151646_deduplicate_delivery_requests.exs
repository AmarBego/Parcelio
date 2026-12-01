defmodule Parcelio.Repo.Migrations.DeduplicateDeliveryRequests do
  use Ecto.Migration

  def change do
    alter table(:delivery_api_requests) do
      add :dispatch_key, :string
    end

    create unique_index(:delivery_api_requests, [:dispatch_key])

    drop unique_index(:delivery_assessments, [:parcel_id, :context_hash, :period, :source])

    create unique_index(:delivery_assessments, [:parcel_id, :context_hash, :period],
             where: "source = 'openai' OR outdated_at IS NULL",
             name: :delivery_assessments_current_context_index
           )
  end
end
