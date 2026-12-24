# frozen_string_literal: true

require "test_helper"
require "open3"
require "rbconfig"

class ContextTest < Minitest::Test
  # In a process of its own, as it is meant for programs that do not load the rest.
  def test_context_only_runs_the_block_outside_a_binary
    output, status = Open3.capture2e(
      RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-r", "kompo/context",
      "-e", "p Kompo.context { Kompo.context? }, Kompo.context { 42 }, defined?(Taski)"
    )

    assert status.success?, output
    assert_equal "false\n42\nnil\n", output
  end

  def test_context_can_be_loaded_beside_the_packer
    require "kompo/context"

    assert_equal 42, Kompo.context { 42 }
  end
end
