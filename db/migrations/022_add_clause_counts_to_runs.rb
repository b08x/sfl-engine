# frozen_string_literal: true

# Per-run clause-level counts: how many clauses were written and how many
# fell back to defaults. Complements the item-level `done` and `failed` counts.
Sequel.migration do
  change do
    alter_table :runs do
      add_column :clauses, Integer, null: false, default: 0
      add_column :defaulted, Integer, null: false, default: 0
    end
  end
end
