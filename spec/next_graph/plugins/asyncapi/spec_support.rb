# frozen_string_literal: true

module AsyncapiSpecSupport
  AVAILABLE = begin
    require "lutaml/asyncapi"
    true
  rescue LoadError
    false
  end

  SKIP_REASON =
    "lutaml-asyncapi is not in this bundle (Gemfile dependency pending)"
end
