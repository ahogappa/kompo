# frozen_string_literal: true

# Stands in for the Kompo.context of a packed binary, where this file counts as
# loaded already. Lets the same program run with plain ruby, which has nothing to
# choose between: every file is a real one.
module Kompo
  def self.context = yield

  def self.context? = false
end
