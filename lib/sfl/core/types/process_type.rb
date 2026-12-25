# frozen_string_literal: true

module SFL
  module Core
    module Types
      # Transitivity process types (Ideational).
      ProcessType = String.enum("material", "mental", "relational", "verbal", "behavioral", "existential", "minor")
    end
  end
end
