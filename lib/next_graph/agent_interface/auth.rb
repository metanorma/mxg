# frozen_string_literal: true

require "openssl"
require "digest"
require "lutaml/model"

module NextGraph
  module AgentInterface
    # The per-principal limits declared as data: maximum request size in
    # bytes, maximum snapshot node count and the call-rate window.
    class Limits < Lutaml::Model::Serializable
      attribute :max_request_bytes, :integer
      attribute :max_nodes, :integer
      attribute :max_calls_per_window, :integer
      attribute :window_seconds, :integer

      key_value do
        map "max_request_bytes", to: :max_request_bytes
        map "max_nodes", to: :max_nodes
        map "max_calls_per_window", to: :max_calls_per_window
        map "window_seconds", to: :window_seconds
      end

      def window
        value = window_seconds.to_i
        value.positive? ? value : 60
      end
    end

    # One authenticated principal of the agent interface: its identity, the
    # SHA-256 of its bearer token (the token itself is never stored),
    # allowed scopes and limits. A scope `"*"` allows every operation and
    # `"namespace:*"` allows every operation in that scope namespace.
    class Principal < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :name, :string
      attribute :token_sha256, :string
      attribute :scopes, :string, collection: true, default: -> { [] }
      attribute :limits, Limits

      key_value do
        map "id", to: :id
        map "name", to: :name
        map "token_sha256", to: :token_sha256
        map "scopes", to: :scopes
        map "limits", to: :limits
      end

      def allows?(scope)
        required = scope.to_s
        return true if required.empty?

        allowed = Array(scopes).map(&:to_s)
        return true if allowed.include?("*") || allowed.include?(required)

        namespace = required.split(":", 2).first
        allowed.include?("#{namespace}:*")
      end
    end

    # The authentication policy declared as data (YAML or JSON): whether
    # authentication is required and the principals with their scopes and
    # limits. `AuthPolicy.open` is the permissive anonymous policy used
    # when the service runs without authentication.
    class AuthPolicy < Lutaml::Model::Serializable
      SCHEMA_VERSION = "1"
      ANONYMOUS_ID = "anonymous"

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :require_authentication, :boolean
      attribute :principals, Principal, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "require_authentication", to: :require_authentication
        map "principals", to: :principals
      end

      def self.open
        new(
          schema_version: SCHEMA_VERSION,
          require_authentication: false,
          principals: [anonymous_principal_record],
        )
      end

      def self.anonymous_principal_record
        Principal.new(
          id: ANONYMOUS_ID, name: ANONYMOUS_ID, scopes: ["*"],
        )
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end

      def self.hash_token(token)
        Digest::SHA256.hexdigest(token.to_s)
      end

      def require_authentication?
        require_authentication != false
      end

      def anonymous_principal
        principals.find { |principal| principal.id.to_s == ANONYMOUS_ID } ||
          self.class.anonymous_principal_record
      end

      # the principal whose token digest matches the supplied bearer token
      # (constant-time compare), or nil
      def authenticate(token)
        return anonymous_principal unless require_authentication?

        value = token.to_s
        return nil if value.empty?

        digest = self.class.hash_token(value)
        principals.find do |principal|
          expected = principal.token_sha256.to_s
          next false if expected.empty? || expected.bytesize != digest.bytesize

          OpenSSL.secure_compare(expected, digest)
        end
      end
    end
  end
end
