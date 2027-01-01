# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # One roster entry paired with its conversion state: the roster's
    # declared status, the conversion status/package/signature, and whether
    # the package is converted and signed.
    class RolloutEntry
      attr_reader :ref, :id, :kind, :roster_status, :conversion_status,
                  :package_path, :signature_key_id, :detail

      def initialize(ref:, id:, kind:, roster_status:, conversion_status: nil,
                     package_path: nil, signature_key_id: nil, detail: nil,
                     signed: false)
        @ref = ref.to_s
        @id = id.to_s
        @kind = kind.to_s
        @roster_status = roster_status.to_s
        text = conversion_status.to_s
        @conversion_status = text.empty? ? nil : text
        @package_path = package_path
        @signature_key_id = signature_key_id
        @detail = detail
        @signed = signed == true
      end

      def complete?
        conversion_status == "complete"
      end

      def signed?
        @signed
      end

      def failed?
        conversion_status == "failed"
      end

      def started?
        !conversion_status.nil?
      end

      def report
        {
          "ref" => ref,
          "id" => id,
          "kind" => kind,
          "roster_status" => roster_status,
          "conversion_status" => conversion_status,
          "complete" => complete?,
          "signed" => signed?,
          "package_path" => package_path,
          "signature_key_id" => signature_key_id,
          "detail" => detail,
        }.reject { |key, value| value.nil? && key != "conversion_status" }
      end
    end

    # The fleet rollout report (#51): every flavor/taste roster entry with
    # the conversion state that landed its data package. Tracks per-package
    # completion and signing so the fleet can be rolled out package by
    # package and the remaining unstarted/unsigned entries reported.
    class Rollout
      attr_reader :roster, :state, :entries

      def initialize(roster:, state: nil)
        @roster = roster
        @state = state
        @entries = Array(roster.entries).map { |entry| rollout_entry(entry) }
      end

      def complete?
        entries.all?(&:complete?)
      end

      def signed?
        entries.all?(&:signed?)
      end

      def entry(id)
        entries.find { |item| item.id == id.to_s || item.ref == id.to_s }
      end

      def summary
        {
          "roster_entries" => entries.size,
          "complete" => entries.count(&:complete?),
          "signed" => entries.count(&:signed?),
          "failed" => entries.count(&:failed?),
          "pending" => entries.count do |item|
            item.started? && !item.complete? && !item.failed?
          end,
          "unstarted" => entries.count { |item| !item.started? },
          "reference" => entries.count { |item| item.roster_status == "reference" },
          "in_progress" => entries.count { |item| item.roster_status == "in_progress" },
          "planned" => entries.count { |item| item.roster_status == "planned" },
        }
      end

      def report
        {
          "schema_version" => SCHEMA_VERSION,
          "summary" => summary,
          "entries" => entries.map(&:report),
        }
      end

      private

      def rollout_entry(roster_entry)
        target = state_target(roster_entry)
        RolloutEntry.new(
          ref: roster_entry.ref,
          id: roster_entry.id,
          kind: roster_entry.kind,
          roster_status: roster_entry.status,
          conversion_status: target&.status,
          package_path: target&.package_path,
          signature_key_id: target&.signature&.key_id,
          detail: target&.detail,
          signed: target&.signed? == true,
        )
      end

      def state_target(roster_entry)
        return nil if state.nil?

        candidates = [
          roster_entry.id,
          "#{roster_entry.kind}-#{roster_entry.id}",
        ].map(&:to_s).uniq
        Array(state.targets).find do |target|
          next false unless candidates.include?(target.id.to_s)
          next true if target.kind.to_s.empty?

          target.kind.to_s == roster_entry.kind.to_s
        end
      end
    end
  end
end
