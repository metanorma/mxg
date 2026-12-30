# frozen_string_literal: true

require "time"

module NextGraph
  module AgentInterface
    # The execution context passed to an operation: the service's typed
    # dependencies (trust policy, signer, vocabulary federation, archive
    # renderer registry, operation registry) and the resolved time of the
    # call.
    class Context
      attr_reader :trust_policy, :signer, :federation, :renderers, :registry,
                  :now

      def initialize(trust_policy: nil, signer: nil, federation: nil,
                     renderers: nil, registry: nil, now: Time.now.utc)
        @trust_policy = trust_policy
        @signer = signer
        @federation = federation
        @renderers = renderers
        @registry = registry
        @now = now
      end
    end

    # The agent interface service: authenticates and authorizes requests
    # against the AuthPolicy declared as data, enforces the principal's
    # request-size, graph-size and rate limits, dispatches to the operation
    # registry and attaches the reproducibility Receipt and Usage to the
    # response.
    class Service
      attr_reader :registry, :auth_policy, :trust_policy, :signer, :federation,
                  :renderers, :clock

      def initialize(registry: nil, auth_policy: nil, trust_policy: nil,
                     signer: nil, federation: nil, renderers: nil, now: nil)
        @registry = registry || Registry.default
        @auth_policy = auth_policy || AuthPolicy.open
        @trust_policy = trust_policy
        @signer = signer
        @federation = federation
        @renderers = renderers
        @clock = now
        @calls = {}
      end

      def capabilities
        @registry.capabilities
      end

      def handle(request)
        now = current_time
        unless request.is_a?(Request)
          return failure_response(
            request: nil, operation_name: nil, capability: nil,
            status: "error",
            diagnostic: AgentInterface.error_diagnostic(
              "request must be a typed AgentInterface::Request",
              code: "mxg:interface/invalid-request",
            ),
            usage: Usage.new,
          )
        end

        operation_name = request.operation.to_s
        request_bytes = request_bytes_for(request)
        graph_nodes = request.graph_nodes
        operation = operation_name.empty? ? nil : @registry.operation(operation_name)
        capability = operation&.capability

        principal = authenticate(request, capability)
        if principal.nil?
          diagnostic =
            if request.credential.to_s.empty?
              AgentInterface.error_diagnostic(
                "request is not authenticated: a credential is required",
                code: "mxg:interface/unauthenticated",
                remediation: "supply a principal credential in the request",
              )
            else
              AgentInterface.error_diagnostic(
                "request credential does not match a configured principal",
                code: "mxg:interface/invalid-credential",
              )
            end
          return failure_response(
            request: request, operation_name: operation_name,
            capability: capability, status: "unauthorized",
            diagnostic: diagnostic,
            usage: build_usage(request_bytes: request_bytes,
                               graph_nodes: graph_nodes),
          )
        end

        if operation_name.empty?
          return failure_response(
            request: request, operation_name: nil, capability: nil,
            status: "error",
            diagnostic: AgentInterface.error_diagnostic(
              "request has no operation", code: "mxg:interface/invalid-request",
            ),
            principal: principal,
            usage: build_usage(request_bytes: request_bytes,
                               graph_nodes: graph_nodes),
          )
        end

        if operation.nil?
          return failure_response(
            request: request, operation_name: operation_name,
            capability: nil, status: "error",
            diagnostic: AgentInterface.error_diagnostic(
              "unknown agent interface operation #{operation_name.inspect}",
              code: "mxg:interface/unknown-operation",
              params: { "operation" => operation_name,
                        "supported" => @registry.names },
              remediation: "use one of #{@registry.names.join(', ')}",
            ),
            principal: principal,
            usage: build_usage(request_bytes: request_bytes,
                               graph_nodes: graph_nodes),
          )
        end

        unless capability.public? || principal.allows?(capability.scope)
          return failure_response(
            request: request, operation_name: operation_name,
            capability: capability, status: "forbidden",
            diagnostic: AgentInterface.error_diagnostic(
              "principal #{principal.id.inspect} is not allowed to call " \
              "#{operation_name.inspect} (requires scope #{capability.scope.inspect})",
              code: "mxg:interface/scope-denied",
              params: { "principal" => principal.id,
                        "operation" => operation_name,
                        "scope" => capability.scope.to_s },
              remediation: "grant the required scope to the principal",
            ),
            principal: principal,
            usage: build_usage(request_bytes: request_bytes,
                               graph_nodes: graph_nodes, limits: principal.limits),
          )
        end

        limits = principal.limits
        usage_base = build_usage(
          request_bytes: request_bytes, graph_nodes: graph_nodes, limits: limits,
        )
        if limits && limits.max_request_bytes.to_i.positive? &&
            request_bytes > limits.max_request_bytes.to_i
          return failure_response(
            request: request, operation_name: operation_name,
            capability: capability, status: "limited",
            diagnostic: AgentInterface.error_diagnostic(
              "request size #{request_bytes} bytes exceeds the principal limit " \
              "#{limits.max_request_bytes} bytes",
              code: "mxg:interface/request-too-large",
              params: { "principal" => principal.id,
                        "request_bytes" => request_bytes,
                        "max_request_bytes" => limits.max_request_bytes.to_i },
            ),
            principal: principal, usage: usage_base,
          )
        end
        if limits && limits.max_nodes.to_i.positive? &&
            graph_nodes > limits.max_nodes.to_i
          return failure_response(
            request: request, operation_name: operation_name,
            capability: capability, status: "limited",
            diagnostic: AgentInterface.error_diagnostic(
              "graph snapshot with #{graph_nodes} nodes exceeds the principal " \
              "limit #{limits.max_nodes} nodes",
              code: "mxg:interface/graph-too-large",
              params: { "principal" => principal.id,
                        "graph_nodes" => graph_nodes,
                        "max_nodes" => limits.max_nodes.to_i },
            ),
            principal: principal, usage: usage_base,
          )
        end

        rate = track_call(principal, limits, now)
        usage = build_usage(
          request_bytes: request_bytes, graph_nodes: graph_nodes, limits: limits,
          calls_in_window: rate[:calls], calls_limit: rate[:limit],
          window_seconds: rate[:window],
        )
        if rate[:exceeded]
          return failure_response(
            request: request, operation_name: operation_name,
            capability: capability, status: "limited",
            diagnostic: AgentInterface.error_diagnostic(
              "principal #{principal.id.inspect} exceeded the call limit " \
              "#{rate[:limit]} per #{rate[:window]} seconds",
              code: "mxg:interface/rate-limited",
              params: { "principal" => principal.id, "calls" => rate[:calls],
                        "limit" => rate[:limit],
                        "window_seconds" => rate[:window] },
              remediation: "wait for the rate-limit window to pass",
            ),
            principal: principal, usage: usage,
          )
        end

        context = Context.new(
          trust_policy: @trust_policy, signer: @signer,
          federation: @federation, renderers: @renderers,
          registry: @registry, now: now,
        )
        operation_result =
          begin
            value = operation.call(request, context)
            unless value.is_a?(OperationResult)
              raise Error.new(
                "operation #{operation_name.inspect} did not return an OperationResult",
                code: "mxg:interface/invalid-operation",
              )
            end
            value
          rescue GraphError => e
            OperationResult.new(diagnostics: [GraphDiagnostic.from_error(e)])
          rescue ArgumentError => e
            OperationResult.new(
              diagnostics: [
                AgentInterface.error_diagnostic(
                  e.message, code: "mxg:interface/invalid-argument",
                ),
              ],
            )
          end

        records = Array(operation_result.diagnostics).map do |diagnostic|
          AgentInterface.diagnostic_record(diagnostic)
        end
        status = records.any?(&:error?) ? "error" : "ok"
        result = operation_result.result || Result.new
        response(
          request: request, operation_name: operation_name,
          capability: capability, principal: principal, status: status,
          result: result, diagnostics: records,
          artifacts: operation_result.artifacts, usage: usage,
        )
      end

      private

      def current_time
        value = @clock
        time =
          if value.nil?
            Time.now.utc
          elsif value.is_a?(Time)
            value
          else
            value.call
          end
        time = Time.iso8601(time.to_s) unless time.is_a?(Time)
        time.getutc
      end

      def authenticate(request, capability)
        public_operation = capability && capability.public?
        if public_operation
          credential = request.credential.to_s
          if @auth_policy.require_authentication? && !credential.empty?
            return @auth_policy.authenticate(credential)
          end

          return @auth_policy.anonymous_principal
        end
        @auth_policy.authenticate(request.credential)
      end

      def request_bytes_for(request)
        GraphCanonical.json(AgentInterface.request_payload(request)).bytesize
      end

      def track_call(principal, limits, now)
        max_calls = limits&.max_calls_per_window.to_i
        unless max_calls.positive?
          return { exceeded: false, calls: nil, limit: nil, window: nil }
        end

        window = limits.window
        calls = (@calls[principal.id.to_s] ||= [])
        cutoff = now - window
        calls.reject! { |time| time < cutoff }
        if calls.size >= max_calls
          return {
            exceeded: true, calls: calls.size, limit: max_calls, window: window,
          }
        end

        calls << now
        { exceeded: false, calls: calls.size, limit: max_calls, window: window }
      end

      def build_usage(request_bytes:, graph_nodes:, limits: nil,
                      calls_in_window: nil, calls_limit: nil,
                      window_seconds: nil)
        max_request = limits&.max_request_bytes.to_i
        max_nodes = limits&.max_nodes.to_i
        Usage.new(
          request_bytes: request_bytes,
          graph_nodes: graph_nodes,
          calls_in_window: calls_in_window,
          calls_limit: calls_limit,
          window_seconds: window_seconds,
          max_nodes: max_nodes.positive? ? max_nodes : nil,
          max_request_bytes: max_request.positive? ? max_request : nil,
        )
      end

      def failure_response(request:, operation_name:, capability:, status:,
                           diagnostic:, principal: nil, usage: nil)
        records = [AgentInterface.diagnostic_record(diagnostic)]
        response(
          request: request, operation_name: operation_name,
          capability: capability, principal: principal, status: status,
          result: Result.new, diagnostics: records, artifacts: [],
          usage: usage || Usage.new,
        )
      end

      def response(request:, operation_name:, capability:, principal:, status:,
                   result:, diagnostics:, artifacts:, usage:)
        receipt = build_receipt(
          request: request, operation_name: operation_name,
          capability: capability, principal: principal, result: result,
          diagnostics: diagnostics, artifacts: artifacts,
        )
        Response.new(
          protocol_version: PROTOCOL_VERSION,
          request_id: request&.request_id,
          operation: operation_name.to_s.empty? ? nil : operation_name,
          status: status,
          result: result,
          diagnostics: diagnostics,
          receipt: receipt,
          usage: usage,
        )
      end

      def build_receipt(request:, operation_name:, capability:, principal:,
                        result:, diagnostics:, artifacts:)
        request_sha =
          if request.is_a?(Request)
            AgentInterface.request_sha256(request)
          end
        output_sha = GraphCanonical.digest(
          "result" => GraphCanonical.value(result.to_hash),
          "diagnostics" => diagnostics.map(&:to_hash),
        )
        scope = capability ? capability.scope.to_s : ""
        Receipt.new(
          operation: operation_name.to_s.empty? ? nil : operation_name,
          operation_version: capability&.version,
          principal: principal&.id,
          scope: scope.empty? ? nil : scope,
          deterministic: capability&.deterministic == true,
          request_sha256: request_sha,
          output_sha256: output_sha,
          artifacts: artifacts,
        )
      end
    end
  end
end
