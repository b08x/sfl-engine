# frozen_string_literal: true

# Raw provider-reported request parameters (e.g. OpenRouter's
# supported_parameters array). Supports structured-output wire-mode selection
# and future OpenRouter Batch API preflight.
Sequel.migration do
  change do
    add_column :models, :supported_parameters, :jsonb, null: false, default: Sequel.lit("'[]'::jsonb")
  end
end
