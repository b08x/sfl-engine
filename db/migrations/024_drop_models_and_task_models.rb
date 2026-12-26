# frozen_string_literal: true

# Drops the retired `task_models` and `models` tables now that task-model
# configuration lives in `config/models.yml` (or `SFL_MODELS_CONFIG`).
# Historical migrations 018, 019, and 021 remain intact.
Sequel.migration do
  up do
    drop_table?(:task_models)
    drop_table?(:models)
  end

  down do
    create_table?(:models) do
      primary_key :id
      String :provider, null: false
      String :model_id, null: false
      String :name
      Integer :context_window
      column :capabilities, "text[]", null: false, default: Sequel.lit("'{}'::text[]")
      column :supported_parameters, :jsonb, null: false, default: Sequel.lit("'[]'::jsonb")
      Boolean :available, null: false, default: true
      Time :synced_at, null: false, default: Sequel::CURRENT_TIMESTAMP
      unique %i[provider model_id]
    end

    create_table?(:task_models) do
      String :task, primary_key: true
      String :provider, null: false
      String :model_id, null: false
      String :updated_by
      Time :updated_at, null: false, default: Sequel::CURRENT_TIMESTAMP
    end
  end
end
