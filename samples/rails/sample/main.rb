# frozen_string_literal: true

APP_PATH = File.expand_path("config/application", __dir__)
require_relative "config/boot"

require "rails/commands"
require "kompo/context"

# Rails reads its views, locales and config.ru while it runs. The threads of the
# server are made inside, so requests are too.
Kompo.context do
  Rails::Command.invoke("server", ["-p", "3000", "-b", "0.0.0.0", "--pid=/tmp/rails_server.pid"])
end
