# frozen_string_literal: true

require "openssl"
require "digest"
require "json"
require "time"
require "fileutils"
require "lutaml/model"

module NextGraph
  # Signed data packages (#49): a package is a directory of payload files
  # plus a manifest (`Manifest` — per-file entries, the payload checksum and
  # the digest of its signed artifact lineage records) and a signature
  # envelope (`Envelope` — manifest + `Signature`).
  #
  # The signature covers the canonical digest of the manifest, which binds
  # the payload file digests and the lineage digest; a tampered payload
  # file, manifest or lineage record fails verification, and a valid
  # package loads offline from its directory alone.
  #
  # Key management is declared as data: a `TrustPolicy` (lutaml-model, YAML
  # or JSON) lists the `TrustedKey`s (key id, algorithm, key material,
  # validity window, revocation). The signer interface (`Signer` /
  # `HmacSigner`) is pluggable, as are verification algorithms
  # (`Verifier.register`).
  class SignedPackage
    SCHEMA_VERSION = "1"
    ENVELOPE_FILENAME = "mxg-package.json"
    LINEAGE_FILENAME = "mxg-lineage.json"
    HMAC_ALGORITHM = "hmac-sha256"

    # a signed package that fails verification or cannot be loaded
    class Error < GraphError
      DEFAULT_CODE = "mxg:package/error"
    end

    # One payload file entry of the manifest: the relative path, its
    # SHA-256 checksum and its size in bytes.
    class Entry < Lutaml::Model::Serializable
      attribute :path, :string
      attribute :sha256, :string
      attribute :size, :integer

      key_value do
        map "path", to: :path
        map "sha256", to: :sha256
        map "size", to: :size
      end
    end

    # The package manifest: its schema version, package id, the payload
    # checksum over the entries, the digest of the signed lineage records
    # (`lineage_sha256`, when the package carries lineage) and the sorted
    # payload entries.
    class Manifest < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :package_id, :string
      attribute :payload_sha256, :string
      attribute :lineage_sha256, :string
      attribute :entries, Entry, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "package_id", to: :package_id
        map "payload_sha256", to: :payload_sha256
        map "lineage_sha256", to: :lineage_sha256
        map "entries", to: :entries
      end

      # canonical digest of the manifest: what the signature covers
      def digest
        GraphCanonical.digest(to_hash)
      end
    end

    # A signature over canonical bytes: the algorithm, signing key id,
    # signing timestamp (for long-term validation against key validity
    # windows), the signed bytes' SHA-256 and the signature value.
    class Signature < Lutaml::Model::Serializable
      attribute :algorithm, :string
      attribute :key_id, :string
      attribute :signed_at, :string
      attribute :signed_sha256, :string
      attribute :value, :string

      key_value do
        map "algorithm", to: :algorithm
        map "key_id", to: :key_id
        map "signed_at", to: :signed_at
        map "signed_sha256", to: :signed_sha256
        map "value", to: :value
      end
    end

    # The package signature envelope: the manifest together with the
    # signature over its canonical bytes.
    class Envelope < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :manifest, Manifest
      attribute :signature, Signature

      key_value do
        map "schema_version", to: :schema_version
        map "manifest", to: :manifest
        map "signature", to: :signature
      end
    end

    # A standalone signature over artifact lineage records (#18): the
    # lineage digest and the signature over the canonical lineage bytes.
    class LineageAttestation < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :lineage_sha256, :string
      attribute :signature, Signature

      key_value do
        map "schema_version", to: :schema_version
        map "lineage_sha256", to: :lineage_sha256
        map "signature", to: :signature
      end
    end

    # The pluggable signer interface: an implementation answers its key id
    # and algorithm and signs canonical bytes, returning the signature
    # value as a string.
    class Signer
      def key_id
        raise NotImplementedError, "#{self.class}#key_id is not implemented"
      end

      def algorithm
        raise NotImplementedError, "#{self.class}#algorithm is not implemented"
      end

      def sign(_bytes)
        raise NotImplementedError, "#{self.class}#sign is not implemented"
      end
    end

    # The built-in signer: HMAC-SHA256 over the canonical bytes with a
    # shared secret (stdlib OpenSSL, no external crypto gem).
    class HmacSigner < Signer
      attr_reader :key_id

      def initialize(key_id:, secret:)
        @key_id = key_id.to_s
        @secret = secret.to_s
      end

      def algorithm
        HMAC_ALGORITHM
      end

      def sign(bytes)
        OpenSSL::HMAC.hexdigest("SHA256", @secret, bytes)
      end
    end

    # The pluggable verification interface: one verifier class per
    # algorithm, registered with `Verifier.register`. The trust policy's
    # key material is supplied by the caller.
    class Verifier
      class << self
        def registry
          @registry ||= {}
        end

        def register(algorithm, verifier_class)
          registry[algorithm.to_s] = verifier_class
        end

        def for(algorithm)
          registry[algorithm.to_s]
        end
      end

      def verify(bytes:, signature:, key:)
        raise NotImplementedError, "#{self.class}#verify is not implemented"
      end
    end

    # The built-in verifier for HMAC-SHA256 signatures.
    class HmacVerifier < Verifier
      def verify(bytes:, signature:, key:)
        expected = OpenSSL::HMAC.hexdigest("SHA256", key.to_s, bytes)
        OpenSSL.secure_compare(expected, signature.to_s)
      end
    end

    Verifier.register(HMAC_ALGORITHM, HmacVerifier)

    # One key of a trust policy: the signing key declared as data — its
    # id, algorithm, verification key material (`key` in the policy data),
    # owner, validity window and revocation flag.
    class TrustedKey < Lutaml::Model::Serializable
      attribute :key_id, :string
      attribute :algorithm, :string
      attribute :material, :string
      attribute :owner, :string
      attribute :valid_from, :string
      attribute :valid_until, :string
      attribute :revoked, :boolean

      key_value do
        map "key_id", to: :key_id
        map "algorithm", to: :algorithm
        map "key", to: :material
        map "owner", to: :owner
        map "valid_from", to: :valid_from
        map "valid_until", to: :valid_until
        map "revoked", to: :revoked
      end

      # whether the key is trusted for a signature made at `time`: not
      # revoked and inside its validity window (open ends when unset)
      def usable_at?(time)
        return false if revoked == true

        from = SignedPackage.parse_timestamp(valid_from)
        return false if !valid_from.to_s.strip.empty? && from.nil?
        return false if from && time < from

        limit = SignedPackage.parse_timestamp(valid_until)
        return false if !valid_until.to_s.strip.empty? && limit.nil?
        return false if limit && time > limit

        true
      end
    end

    # The trust policy declared as data (YAML or JSON): the trusted keys,
    # the allowed signature algorithms and whether signatures are
    # required. Keys are checked for revocation and validity at the
    # signature's signing time, so a historical signature made under a
    # key that has since expired remains valid (long-term validation).
    class TrustPolicy < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :require_signature, :boolean
      attribute :allowed_algorithms, :string, collection: true
      attribute :keys, TrustedKey, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "require_signature", to: :require_signature
        map "allowed_algorithms", to: :allowed_algorithms
        map "keys", to: :keys
      end

      def self.load_file(path)
        from_yaml(File.read(path))
      end

      def key(key_id)
        keys.find { |item| item.key_id.to_s == key_id.to_s }
      end

      def algorithm_allowed?(algorithm)
        allowed = Array(allowed_algorithms).map(&:to_s).reject(&:empty?)
        allowed.empty? || allowed.include?(algorithm.to_s)
      end

      def require_signature?
        require_signature != false
      end

      # Build the built-in signer for a trusted key of this policy: the key
      # material declared as data signs the package (HMAC-SHA256), and the
      # same key verifies it. With no +key_id+ the first usable HMAC key is
      # chosen; a missing, revoked, out-of-window or non-HMAC key is a typed
      # error.
      def signer(key_id: nil, at: nil)
        time = at.is_a?(Time) ? at : SignedPackage.parse_timestamp(at)
        time ||= Time.now.utc
        wanted = key_id.to_s.strip
        key = if wanted.empty?
                Array(keys).find do |item|
                  item.algorithm.to_s == SignedPackage::HMAC_ALGORITHM &&
                    item.usable_at?(time)
                end
              else
                self.key(wanted)
              end
        if key.nil?
          code = wanted.empty? ? "mxg:package/no-signing-key" : "mxg:package/unknown-key"
          message = if wanted.empty?
                      "trust policy declares no usable #{SignedPackage::HMAC_ALGORITHM} signing key"
                    else
                      "signature key #{wanted.inspect} is not trusted by the policy"
                    end
          raise SignedPackage::Error.new(message, code: code)
        end
        unless key.algorithm.to_s == SignedPackage::HMAC_ALGORITHM
          raise SignedPackage::Error.new(
            "key #{key.key_id.inspect} algorithm #{key.algorithm.inspect} has no built-in signer",
            code: "mxg:package/unsupported-algorithm",
          )
        end
        unless key.usable_at?(time)
          raise SignedPackage::Error.new(
            "key #{key.key_id.inspect} is revoked or not valid at #{time.utc.iso8601}",
            code: "mxg:package/key-not-usable",
          )
        end

        SignedPackage::HmacSigner.new(key_id: key.key_id, secret: key.material)
      end
    end

    # The result of verifying a package or lineage attestation: a status
    # (:valid / :invalid), typed GraphDiagnostic findings, and the parsed
    # manifest/signature when the envelope was readable.
    class Verification
      attr_reader :status, :diagnostics, :manifest, :signature, :envelope, :root

      def initialize(status:, diagnostics: [], manifest: nil, signature: nil,
                     envelope: nil, root: nil)
        @status = status
        @diagnostics = Array(diagnostics)
        @manifest = manifest
        @signature = signature
        @envelope = envelope
        @root = root
      end

      def valid?
        status == :valid
      end

      def failed?
        !valid?
      end

      def errors
        diagnostics.select(&:error?)
      end

      def warnings
        diagnostics.select(&:warning?)
      end

      def to_report
        {
          "status" => status.to_s,
          "valid" => valid?,
          "manifest" => manifest&.to_hash,
          "signature" => signature&.to_hash,
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }
      end
    end

    # One loaded payload file of a verified package.
    class LoadedFile
      attr_reader :entry, :content

      def initialize(entry:, content:)
        @entry = entry
        @content = content
      end

      def path
        entry.path
      end

      def sha256
        entry.sha256
      end

      def size
        entry.size
      end
    end

    # A verified package loaded offline from its directory: the manifest,
    # signature and the payload files' bytes.
    class LoadedPackage
      attr_reader :root, :manifest, :signature, :files, :verification

      def initialize(root:, manifest:, signature:, files:, verification:)
        @root = root
        @manifest = manifest
        @signature = signature
        @files = Array(files)
        @verification = verification
      end

      def package_id
        manifest.package_id
      end

      def paths
        files.map(&:path)
      end

      def file(path)
        files.find { |item| item.path.to_s == path.to_s }
      end

      def read(path)
        found = file(path)
        found&.content
      end

      # the signed artifact lineage records, when the package carries them
      def lineage_records
        @lineage_records ||= begin
          lineage = file(LINEAGE_FILENAME)
          lineage ? GraphRecord.from(JSON.parse(lineage.content)) : []
        end
      end
    end

    attr_reader :root, :manifest, :signature, :envelope

    def initialize(root:, manifest:, signature: nil, envelope: nil)
      @root = root
      @manifest = manifest
      @signature = signature
      @envelope = envelope || Envelope.new(
        schema_version: SCHEMA_VERSION,
        manifest: manifest,
        signature: signature,
      )
    end

    # write the signature envelope into path (default: the package root)
    def write_envelope(path = File.join(root, ENVELOPE_FILENAME))
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, self.class.envelope_json(envelope))
      path
    end

    class << self
      # The canonical bytes a signature covers: the manifest's canonical
      # JSON (sorted keys, no whitespace).
      def canonical_bytes(manifest)
        GraphCanonical.json(manifest.to_hash)
      end

      # Sign canonical bytes with a signer; returns a typed Signature.
      def sign_payload(bytes, signer:, signed_at: nil)
        unless signer.is_a?(Signer)
          raise ArgumentError,
                "signer must be a SignedPackage::Signer, got #{signer.class}"
        end

        Signature.new(
          algorithm: signer.algorithm,
          key_id: signer.key_id,
          signed_at: normalize_time(signed_at),
          signed_sha256: Digest::SHA256.hexdigest(bytes),
          value: signer.sign(bytes),
        )
      end

      # Verify a signature over canonical bytes against a trust policy.
      # Returns GraphDiagnostic findings (empty when the signature holds).
      def verify_signature(signature:, bytes:, trust_policy:, code_prefix: "mxg:package",
                           channel: "package")
        diagnostics = []
        if signature.nil?
          unless trust_policy.require_signature?
            return diagnostics
          end

          diagnostics << diagnostic(
            "signature is missing",
            code: "#{code_prefix}/unsigned",
            channel: channel,
            remediation: "sign the package with a key trusted by the policy",
          )
          return diagnostics
        end

        signed_sha = Digest::SHA256.hexdigest(bytes)
        if signature.signed_sha256.to_s != signed_sha
          diagnostics << diagnostic(
            "signed digest #{signature.signed_sha256.inspect} does not match " \
            "the canonical bytes #{signed_sha}",
            code: "#{code_prefix}/signed-digest-mismatch",
            channel: channel,
          )
        end

        unless trust_policy.algorithm_allowed?(signature.algorithm)
          diagnostics << diagnostic(
            "signature algorithm #{signature.algorithm.inspect} is not allowed " \
            "by the trust policy",
            code: "#{code_prefix}/algorithm-not-allowed",
            channel: channel,
          )
        end

        key = trust_policy.key(signature.key_id)
        if key.nil?
          diagnostics << diagnostic(
            "signature key #{signature.key_id.inspect} is not trusted",
            code: "#{code_prefix}/unknown-key",
            channel: channel,
            remediation: "add the key to the trust policy or re-sign with a trusted key",
          )
        else
          diagnostics.concat(verify_key(signature, key, code_prefix: code_prefix,
                                                     channel: channel))
        end

        verifier_class = Verifier.for(signature.algorithm)
        if verifier_class.nil?
          diagnostics << diagnostic(
            "no verifier is registered for algorithm #{signature.algorithm.inspect}",
            code: "#{code_prefix}/unsupported-algorithm",
            channel: channel,
          )
        elsif key
          unless verifier_class.new.verify(bytes: bytes,
                                           signature: signature.value,
                                           key: key.material)
            diagnostics << diagnostic(
              "signature does not verify for key #{key.key_id.inspect}",
              code: "#{code_prefix}/signature-invalid",
              channel: channel,
              remediation: "the package or its manifest was modified after signing",
            )
          end
        end

        diagnostics
      end

      # Sign a directory as a package: writes the lineage records file (when
      # given) and the signature envelope, and returns the SignedPackage.
      def sign_directory(root, signer:, package_id: nil, lineage_records: [],
                         signed_at: nil)
        root = File.expand_path(root)
        raise Error.new("package directory #{root} does not exist",
                        code: "mxg:package/directory-missing") unless File.directory?(root)

        records = Array(lineage_records)
        lineage_path = File.join(root, LINEAGE_FILENAME)
        if records.any?
          File.write(lineage_path, GraphCanonical.json(records))
        elsif File.file?(lineage_path)
          raise Error.new(
            "lineage records file #{LINEAGE_FILENAME} exists but no lineage records were given",
            code: "mxg:package/lineage-stale",
          )
        end

        entries = entries_for(root, exclude: [ENVELOPE_FILENAME])
        manifest = Manifest.new(
          schema_version: SCHEMA_VERSION,
          package_id: default_package_id(root, package_id),
          payload_sha256: payload_digest(entries),
          lineage_sha256: records.any? ? GraphCanonical.digest(records) : nil,
          entries: entries,
        )
        signature = sign_payload(canonical_bytes(manifest), signer: signer,
                                                          signed_at: signed_at)
        new(root: root, manifest: manifest, signature: signature)
          .tap(&:write_envelope)
      end

      # Verify a signed package directory offline. Never raises for a
      # tampered package: the failure is reported as typed diagnostics.
      def verify(root, trust_policy:)
        root = File.expand_path(root)
        diagnostics = []

        envelope_path = File.join(root, ENVELOPE_FILENAME)
        unless File.file?(envelope_path)
          diagnostics << diagnostic(
            "package envelope #{ENVELOPE_FILENAME} is missing",
            code: "mxg:package/envelope-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        envelope = parse_envelope(envelope_path, diagnostics)
        unless envelope
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        manifest = envelope.manifest
        if manifest.nil?
          diagnostics << diagnostic(
            "package envelope has no manifest",
            code: "mxg:package/manifest-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root, envelope: envelope)
        end

        verify_manifest(root, manifest, diagnostics)
        diagnostics.concat(
          verify_signature(
            signature: envelope.signature,
            bytes: canonical_bytes(manifest),
            trust_policy: trust_policy,
          ),
        )

        status = diagnostics.any?(&:error?) ? :invalid : :valid
        Verification.new(
          status: status,
          diagnostics: diagnostics,
          manifest: manifest,
          signature: envelope.signature,
          envelope: envelope,
          root: root,
        )
      end

      # Verify a signed package directory's integrity offline without a
      # trust policy: the envelope parses, the manifest lists every payload
      # file with matching size and SHA-256, the payload checksum covers the
      # entries, the lineage digest matches, and the signature's signed
      # digest covers the canonical manifest bytes. Cryptographic signature
      # verification needs the policy's key material and is done by
      # {verify}; this check catches a tampered or stale envelope with no
      # keys. Returns a Verification with typed diagnostics.
      def verify_integrity(root)
        root = File.expand_path(root)
        diagnostics = []

        envelope_path = File.join(root, ENVELOPE_FILENAME)
        unless File.file?(envelope_path)
          diagnostics << diagnostic(
            "package envelope #{ENVELOPE_FILENAME} is missing",
            code: "mxg:package/envelope-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        envelope = parse_envelope(envelope_path, diagnostics)
        unless envelope
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root)
        end

        manifest = envelope.manifest
        if manifest.nil?
          diagnostics << diagnostic(
            "package envelope has no manifest",
            code: "mxg:package/manifest-missing",
          )
          return Verification.new(status: :invalid, diagnostics: diagnostics,
                                  root: root, envelope: envelope)
        end

        verify_manifest(root, manifest, diagnostics)
        signature = envelope.signature
        if signature.nil?
          diagnostics << diagnostic(
            "signature is missing",
            code: "mxg:package/unsigned",
          )
        else
          signed_sha = Digest::SHA256.hexdigest(canonical_bytes(manifest))
          if signature.signed_sha256.to_s != signed_sha
            diagnostics << diagnostic(
              "signed digest #{signature.signed_sha256.inspect} does not match " \
              "the canonical manifest bytes #{signed_sha}",
              code: "mxg:package/signed-digest-mismatch",
            )
          end
        end

        status = diagnostics.any?(&:error?) ? :invalid : :valid
        Verification.new(
          status: status,
          diagnostics: diagnostics,
          manifest: manifest,
          signature: signature,
          envelope: envelope,
          root: root,
        )
      end

      # Verify and load a signed package offline; raises Error with the
      # verification diagnostics when the package is tampered or unsigned.
      def load(root, trust_policy:)
        verification = verify(root, trust_policy: trust_policy)
        unless verification.valid?
          raise_verification(verification, "signed package")
        end

        files = verification.manifest.entries.map do |entry|
          LoadedFile.new(
            entry: entry,
            content: File.binread(File.join(verification.root, entry.path)),
          )
        end
        LoadedPackage.new(
          root: verification.root,
          manifest: verification.manifest,
          signature: verification.signature,
          files: files,
          verification: verification,
        )
      end

      # Sign artifact lineage records (#18) as a standalone attestation.
      def sign_lineage(records:, signer:, signed_at: nil)
        values = Array(records)
        LineageAttestation.new(
          schema_version: SCHEMA_VERSION,
          lineage_sha256: GraphCanonical.digest(values),
          signature: sign_payload(GraphCanonical.json(values), signer: signer,
                                                                signed_at: signed_at),
        )
      end

      # Verify a lineage attestation against the lineage records and a
      # trust policy.
      def verify_lineage(records:, attestation:, trust_policy:)
        values = Array(records)
        diagnostics = []
        computed = GraphCanonical.digest(values)
        if attestation.lineage_sha256.to_s != computed
          diagnostics << diagnostic(
            "lineage digest #{attestation.lineage_sha256.inspect} does not match " \
            "the lineage records #{computed}",
            code: "mxg:package/lineage-mismatch",
          )
        end
        diagnostics.concat(
          verify_signature(
            signature: attestation.signature,
            bytes: GraphCanonical.json(values),
            trust_policy: trust_policy,
          ),
        )
        status = diagnostics.any?(&:error?) ? :invalid : :valid
        Verification.new(status: status, diagnostics: diagnostics,
                         manifest: nil, signature: attestation.signature)
      end

      # an envelope (or archive manifest) serialized as canonical pretty JSON
      def envelope_json(envelope)
        "#{JSON.pretty_generate(GraphCanonical.sorted(GraphCanonical.value(envelope.to_hash)))}\n"
      end

      # a typed diagnostic on the package channel
      def diagnostic(message, code:, severity: GraphDiagnostic::ERROR,
                     channel: "package", params: nil, remediation: nil)
        GraphDiagnostic.new(
          severity: severity, message: message, code: code,
          channel: channel, params: params, remediation: remediation,
        )
      end

      def parse_timestamp(value)
        text = value.to_s
        return nil if text.strip.empty?

        Time.iso8601(text)
      rescue ArgumentError
        begin
          Time.parse(text)
        rescue ArgumentError
          nil
        end
      end

      def normalize_time(value)
        return value.utc.iso8601 if value.is_a?(Time)
        return Time.now.utc.iso8601 if value.nil?

        value.to_s
      end

      private

      def verify_key(signature, key, code_prefix:, channel:)
        diagnostics = []
        if key.revoked == true
          diagnostics << diagnostic(
            "signature key #{key.key_id.inspect} is revoked",
            code: "#{code_prefix}/key-revoked",
            channel: channel,
            remediation: "re-sign with a non-revoked key",
          )
        end

        declared = key.algorithm.to_s
        if !declared.empty? && declared != signature.algorithm.to_s
          diagnostics << diagnostic(
            "key #{key.key_id.inspect} is declared for #{declared.inspect}, " \
            "not #{signature.algorithm.inspect}",
            code: "#{code_prefix}/algorithm-mismatch",
            channel: channel,
          )
        end

        signed_at = parse_timestamp(signature.signed_at)
        if signed_at.nil?
          diagnostics << diagnostic(
            "signature timestamp #{signature.signed_at.inspect} is not a valid ISO-8601 time",
            code: "#{code_prefix}/timestamp-invalid",
            channel: channel,
          )
        elsif !key.usable_at?(signed_at)
          diagnostics << diagnostic(
            "key #{key.key_id.inspect} was not valid at signing time #{signature.signed_at}",
            code: "#{code_prefix}/key-not-valid-at-signing",
            channel: channel,
          )
        end
        diagnostics
      end

      def verify_manifest(root, manifest, diagnostics)
        if manifest.schema_version.to_s != SCHEMA_VERSION
          diagnostics << diagnostic(
            "unsupported package schema_version #{manifest.schema_version.inspect}",
            code: "mxg:package/schema-version",
            severity: GraphDiagnostic::WARNING,
          )
        end

        entries = Array(manifest.entries)
        expected_paths = []
        entries.each do |entry|
          path = entry.path.to_s
          expected_paths << path
          if !safe_relative_path?(path)
            diagnostics << diagnostic(
              "manifest entry path #{path.inspect} is not a safe relative path",
              code: "mxg:package/invalid-entry-path",
            )
            next
          end

          full = File.join(root, path)
          unless File.file?(full)
            diagnostics << diagnostic(
              "package payload file #{path.inspect} is missing",
              code: "mxg:package/entry-missing",
            )
            next
          end

          size = File.size(full)
          if entry.size && entry.size.to_i != size
            diagnostics << diagnostic(
              "payload file #{path.inspect} size #{size} does not match manifest #{entry.size}",
              code: "mxg:package/entry-size-mismatch",
            )
          end

          sha = GraphCanonical.file_sha256(full)
          next if entry.sha256.to_s == sha

          diagnostics << diagnostic(
            "payload file #{path.inspect} checksum #{sha} does not match manifest #{entry.sha256}",
            code: "mxg:package/entry-digest-mismatch",
            remediation: "the package payload was modified after signing",
          )
        end

        computed_payload = payload_digest(entries)
        if manifest.payload_sha256.to_s != computed_payload
          diagnostics << diagnostic(
            "manifest payload checksum does not match its entries",
            code: "mxg:package/payload-manifest-mismatch",
          )
        end

        verify_lineage_file(root, manifest, diagnostics)

        GraphCanonical.directory_files(root).each do |relative|
          next if relative == ENVELOPE_FILENAME
          next if expected_paths.include?(relative)

          diagnostics << diagnostic(
            "unexpected file #{relative.inspect} is not listed in the package manifest",
            code: "mxg:package/unexpected-file",
          )
        end
      end

      def verify_lineage_file(root, manifest, diagnostics)
        declared = manifest.lineage_sha256.to_s
        return if declared.empty?

        path = File.join(root, LINEAGE_FILENAME)
        unless File.file?(path)
          diagnostics << diagnostic(
            "lineage records file #{LINEAGE_FILENAME} is missing",
            code: "mxg:package/lineage-missing",
          )
          return
        end

        records = JSON.parse(File.read(path))
        computed = GraphCanonical.digest(records)
        return if declared == computed

        diagnostics << diagnostic(
          "lineage digest #{declared.inspect} does not match the lineage records #{computed}",
          code: "mxg:package/lineage-mismatch",
        )
      rescue JSON::ParserError
        diagnostics << diagnostic(
          "lineage records file #{LINEAGE_FILENAME} is not valid JSON",
          code: "mxg:package/lineage-malformed",
        )
      end

      def parse_envelope(path, diagnostics)
        data = JSON.parse(File.read(path))
        Envelope.from_hash(data)
      rescue JSON::ParserError, TypeError, ArgumentError => e
        diagnostics << diagnostic(
          "package envelope #{ENVELOPE_FILENAME} is malformed: #{e.message}",
          code: "mxg:package/envelope-malformed",
        )
        nil
      end

      def entries_for(root, exclude: [])
        GraphCanonical.directory_files(root).filter_map do |relative|
          next if exclude.include?(relative)

          full = File.join(root, relative)
          Entry.new(
            path: relative,
            sha256: GraphCanonical.file_sha256(full),
            size: File.size(full),
          )
        end.sort_by(&:path)
      end

      def payload_digest(entries)
        GraphCanonical.digest(Array(entries).map(&:to_hash))
      end

      def default_package_id(root, package_id)
        return package_id.to_s unless package_id.to_s.empty?

        File.basename(root)
      end

      def safe_relative_path?(path)
        return false if path.empty? || path.start_with?("/")

        parts = path.split("/")
        parts.none? { |part| part.empty? || part == "." || part == ".." }
      end

      def raise_verification(verification, label)
        first = verification.errors.first
        error = Error.new(
          "#{label} verification failed: " \
          "#{verification.errors.map(&:message).join('; ')}",
          code: first&.code || Error.default_code,
        )
        error.diagnostics = verification.errors
        raise error
      end
    end
  end
end
