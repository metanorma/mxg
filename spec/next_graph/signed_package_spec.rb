# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::SignedPackage do
  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_policy(path, key_id: "k1", secret: "secret-1",
                   algorithm: "hmac-sha256", valid_from: nil,
                   valid_until: nil, revoked: nil,
                   require_signature: true,
                   allowed_algorithms: ["hmac-sha256"])
    lines = [
      'schema_version: "1"',
      "require_signature: #{require_signature}",
    ]
    lines << "allowed_algorithms: [#{allowed_algorithms.join(', ')}]" unless allowed_algorithms.nil?
    lines << "keys:"
    lines << "  - key_id: #{key_id}"
    lines << "    algorithm: #{algorithm}"
    lines << "    key: #{secret}"
    lines << "    owner: test"
    lines << "    valid_from: #{valid_from}" if valid_from
    lines << "    valid_until: #{valid_until}" if valid_until
    lines << "    revoked: #{revoked}" unless revoked.nil?
    File.write(path, "#{lines.join("\n")}\n")
    NextGraph::SignedPackage::TrustPolicy.load_file(path)
  end

  def signer(key_id: "k1", secret: "secret-1")
    NextGraph::SignedPackage::HmacSigner.new(key_id: key_id, secret: secret)
  end

  def build_package(dir, policy_path, signer: signer, lineage_records: [],
                    signed_at: Time.utc(2026, 12, 30, 12, 0, 0))
    write(File.join(dir, "a.txt"), "alpha")
    write(File.join(dir, "sub", "b.txt"), "bravo")
    policy = write_policy(policy_path)
    package = described_class.sign_directory(
      dir, signer: signer, package_id: "pkg-1",
      lineage_records: lineage_records, signed_at: signed_at,
    )
    [package, policy]
  end

  it "signs a directory and loads it offline with a valid trust policy" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")
      write(File.join(dir, "sub", "b.txt"), "bravo")

      package = described_class.sign_directory(
        dir, signer: signer, package_id: "pkg-1",
        signed_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )

      expect(package.manifest.package_id).to eq("pkg-1")
      expect(package.manifest.entries.map(&:path)).to eq(["a.txt", "sub/b.txt"])
      expect(package.manifest.payload_sha256).not_to be_empty
      expect(package.signature.algorithm).to eq("hmac-sha256")
      expect(package.signature.key_id).to eq("k1")
      expect(package.signature.signed_at).to eq("2026-12-30T12:00:00Z")
      expect(File.file?(File.join(dir, "mxg-package.json"))).to eq(true)

      verification = described_class.verify(dir, trust_policy: policy)
      expect(verification).to be_valid
      expect(verification.diagnostics).to be_empty

      loaded = described_class.load(dir, trust_policy: policy)
      expect(loaded.package_id).to eq("pkg-1")
      expect(loaded.paths).to eq(["a.txt", "sub/b.txt"])
      expect(loaded.read("a.txt")).to eq("alpha")
      expect(loaded.read("sub/b.txt")).to eq("bravo")
      expect(loaded.lineage_records).to eq([])
    end
  end

  it "defaults the package id to the directory name" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "release-42")
      write(File.join(dir, "a.txt"), "alpha")
      package = described_class.sign_directory(dir, signer: signer)
      expect(package.manifest.package_id).to eq("release-42")
    end
  end

  it "fails verification when a payload file is tampered" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")
      write(File.join(dir, "b.txt"), "bravo")
      described_class.sign_directory(dir, signer: signer)
      File.write(File.join(dir, "b.txt"), "BRAVO")

      verification = described_class.verify(dir, trust_policy: policy)
      expect(verification).to be_failed
      codes = verification.errors.map(&:code)
      expect(codes).to include("mxg:package/entry-digest-mismatch")

      expect { described_class.load(dir, trust_policy: policy) }
        .to raise_error(NextGraph::SignedPackage::Error) do |error|
          expect(error.code).to eq("mxg:package/entry-digest-mismatch")
          expect(error.diagnostics.map(&:code)).to include("mxg:package/entry-digest-mismatch")
        end
    end
  end

  it "fails verification when a payload file is added outside the manifest" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")
      described_class.sign_directory(dir, signer: signer)
      File.write(File.join(dir, "extra.txt"), "surprise")

      verification = described_class.verify(dir, trust_policy: policy)
      expect(verification).to be_failed
      expect(verification.errors.map(&:code)).to include("mxg:package/unexpected-file")
    end
  end

  it "fails verification when the manifest is tampered" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")
      described_class.sign_directory(dir, signer: signer)
      path = File.join(dir, "mxg-package.json")
      data = JSON.parse(File.read(path))
      data["manifest"]["package_id"] = "tampered"
      File.write(path, JSON.pretty_generate(data))

      verification = described_class.verify(dir, trust_policy: policy)
      expect(verification).to be_failed
      codes = verification.errors.map(&:code)
      expect(codes).to include("mxg:package/signed-digest-mismatch")
      expect(codes).to include("mxg:package/signature-invalid")
    end
  end

  it "reports a missing, malformed or unsigned envelope" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")

      missing = described_class.verify(dir, trust_policy: policy)
      expect(missing).to be_failed
      expect(missing.errors.map(&:code)).to include("mxg:package/envelope-missing")

      File.write(File.join(dir, "mxg-package.json"), "{not json")
      malformed = described_class.verify(dir, trust_policy: policy)
      expect(malformed.errors.map(&:code)).to include("mxg:package/envelope-malformed")

      package = described_class.sign_directory(dir, signer: signer)
      unsigned_envelope = described_class::Envelope.new(
        schema_version: "1", manifest: package.manifest,
      )
      File.write(File.join(dir, "mxg-package.json"),
                 described_class.envelope_json(unsigned_envelope))

      required = described_class.verify(dir, trust_policy: write_policy(File.join(tmp, "required.yaml")))
      expect(required).to be_failed
      expect(required.errors.map(&:code)).to include("mxg:package/unsigned")

      optional = described_class.verify(
        dir, trust_policy: write_policy(File.join(tmp, "optional.yaml"),
                                        require_signature: false),
      )
      expect(optional).to be_valid
    end
  end

  it "loads the trust policy as data and rejects unknown, revoked and out-of-window keys" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"),
                            valid_from: "2026-01-01T00:00:00Z",
                            valid_until: "2026-06-01T00:00:00Z")
      expect(policy.keys.size).to eq(1)
      expect(policy.key("k1").material).to eq("secret-1")
      expect(policy.algorithm_allowed?("hmac-sha256")).to eq(true)
      expect(policy.algorithm_allowed?("ed25519")).to eq(false)

      write(File.join(dir, "a.txt"), "alpha")
      described_class.sign_directory(
        dir, signer: signer, signed_at: Time.utc(2026, 3, 1, 0, 0, 0),
      )
      # key validity is checked at signing time, so a later expiry does not
      # invalidate the archived signature
      expect(described_class.verify(dir, trust_policy: policy)).to be_valid

      unknown = described_class.verify(
        dir,
        trust_policy: write_policy(File.join(tmp, "unknown.yaml"), key_id: "other"),
      )
      expect(unknown.errors.map(&:code)).to include("mxg:package/unknown-key")

      revoked = described_class.verify(
        dir,
        trust_policy: write_policy(File.join(tmp, "revoked.yaml"), revoked: true),
      )
      expect(revoked.errors.map(&:code)).to include("mxg:package/key-revoked")

      not_allowed = described_class.verify(
        dir,
        trust_policy: write_policy(File.join(tmp, "algos.yaml"),
                                   allowed_algorithms: ["ed25519"]),
      )
      expect(not_allowed.errors.map(&:code)).to include("mxg:package/algorithm-not-allowed")

      expired_signing = File.join(tmp, "expired-package")
      write(File.join(expired_signing, "a.txt"), "alpha")
      described_class.sign_directory(
        expired_signing, signer: signer, signed_at: Time.utc(2026, 7, 1, 0, 0, 0),
      )
      check = described_class.verify(expired_signing, trust_policy: policy)
      expect(check.errors.map(&:code)).to include("mxg:package/key-not-valid-at-signing")
    end
  end

  it "binds and verifies signed artifact lineage records" do
    Dir.mktmpdir("mxg-package") do |tmp|
      dir = File.join(tmp, "package")
      policy = write_policy(File.join(tmp, "trust.yaml"))
      write(File.join(dir, "a.txt"), "alpha")
      records = [
        { "artifact" => { "id" => "a1", "checksum" => "c1" }, "inputs" => [] },
        { "artifact" => { "id" => "a2", "checksum" => "c2" }, "inputs" => [] },
      ]
      package = described_class.sign_directory(
        dir, signer: signer, lineage_records: records,
        signed_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )
      expect(package.manifest.lineage_sha256).to eq(NextGraph::GraphCanonical.digest(records))
      expect(File.file?(File.join(dir, "mxg-lineage.json"))).to eq(true)

      loaded = described_class.load(dir, trust_policy: policy)
      expect(loaded.lineage_records.size).to eq(2)
      expect(loaded.lineage_records.first["artifact"]["id"]).to eq("a1")

      File.write(File.join(dir, "mxg-lineage.json"),
                 NextGraph::GraphCanonical.json(records.first(1)))
      tampered = described_class.verify(dir, trust_policy: policy)
      expect(tampered).to be_failed
      codes = tampered.errors.map(&:code)
      expect(codes).to include("mxg:package/entry-digest-mismatch")
      expect(codes).to include("mxg:package/lineage-mismatch")
    end
  end

  it "signs and verifies a standalone lineage attestation" do
    Dir.mktmpdir("mxg-package") do |tmp|
      policy = write_policy(File.join(tmp, "trust.yaml"))
      records = [{ "artifact" => { "id" => "a1" }, "inputs" => [{ "target" => "doc" }] }]
      attestation = described_class.sign_lineage(
        records: records, signer: signer,
        signed_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )
      expect(attestation.lineage_sha256).to eq(NextGraph::GraphCanonical.digest(records))

      valid = described_class.verify_lineage(
        records: records, attestation: attestation, trust_policy: policy,
      )
      expect(valid).to be_valid

      tampered = described_class.verify_lineage(
        records: records.map { |record| record.merge("inputs" => []) },
        attestation: attestation, trust_policy: policy,
      )
      expect(tampered).to be_failed
      codes = tampered.errors.map(&:code)
      expect(codes).to include("mxg:package/lineage-mismatch")
      expect(codes).to include("mxg:package/signature-invalid")

      attestation_round_trip = described_class::LineageAttestation.from_hash(attestation.to_hash)
      expect(attestation_round_trip.lineage_sha256).to eq(attestation.lineage_sha256)
    end
  end

  it "supports a pluggable signer and verifier algorithm" do
    reverse_signer_class = Class.new(NextGraph::SignedPackage::Signer) do
      attr_reader :key_id

      def initialize(key_id)
        @key_id = key_id
      end

      def algorithm
        "spec-reverse-v1"
      end

      def sign(bytes)
        bytes.reverse
      end
    end
    reverse_verifier_class = Class.new(NextGraph::SignedPackage::Verifier) do
      def verify(bytes:, signature:, key:)
        key == "reverse-key" && signature == bytes.reverse
      end
    end
    NextGraph::SignedPackage::Verifier.register("spec-reverse-v1", reverse_verifier_class)

    Dir.mktmpdir("mxg-package") do |tmp|
      policy = write_policy(
        File.join(tmp, "trust.yaml"), key_id: "rev", secret: "reverse-key",
        algorithm: "spec-reverse-v1", allowed_algorithms: ["spec-reverse-v1"],
      )
      dir = File.join(tmp, "package")
      write(File.join(dir, "a.txt"), "alpha")
      described_class.sign_directory(
        dir, signer: reverse_signer_class.new("rev"),
        signed_at: Time.utc(2026, 12, 30, 12, 0, 0),
      )
      verification = described_class.verify(dir, trust_policy: policy)
      expect(verification).to be_valid
      expect(verification.signature.algorithm).to eq("spec-reverse-v1")
    end
  end

  it "requires a Signer instance and a simple payload signer interface" do
    expect { described_class.sign_payload("bytes", signer: Object.new) }
      .to raise_error(ArgumentError, /Signer/)
    custom = Class.new(NextGraph::SignedPackage::Signer) do
      def key_id = "custom"
      def algorithm = "custom-v1"
      def sign(bytes) = "sig:#{bytes}"
    end
    signature = described_class.sign_payload(
      "bytes", signer: custom.new, signed_at: Time.utc(2026, 1, 1),
    )
    expect(signature.key_id).to eq("custom")
    expect(signature.value).to eq("sig:bytes")
    expect(signature.signed_at).to eq("2026-01-01T00:00:00Z")
    expect(signature.signed_sha256).to eq(Digest::SHA256.hexdigest("bytes"))
  end

  it "builds the built-in signer from a trust policy key" do
    policy = NextGraph::SignedPackage::TrustPolicy.from_yaml(<<~YAML)
      schema_version: "1"
      require_signature: true
      allowed_algorithms: [hmac-sha256]
      keys:
        - {key_id: k1, algorithm: hmac-sha256, key: secret-1, owner: test, valid_from: "2026-01-01T00:00:00Z", valid_until: "2027-01-01T00:00:00Z"}
        - {key_id: k2, algorithm: hmac-sha256, key: other, owner: test, revoked: true}
    YAML
    policy_signer = policy.signer(at: Time.utc(2026, 6, 1))
    expect(policy_signer).to be_a(NextGraph::SignedPackage::HmacSigner)
    expect(policy_signer.key_id).to eq("k1")
    expect(policy_signer.sign("bytes"))
      .to eq(OpenSSL::HMAC.hexdigest("SHA256", "secret-1", "bytes"))

    expect { policy.signer(key_id: "k2", at: Time.utc(2026, 6, 1)) }
      .to raise_error(NextGraph::SignedPackage::Error) do |error|
        expect(error.code).to eq("mxg:package/key-not-usable")
        expect(error.message).to include("revoked")
      end
    expect { policy.signer(key_id: "missing") }
      .to raise_error(NextGraph::SignedPackage::Error) do |error|
        expect(error.code).to eq("mxg:package/unknown-key")
      end
    expect { policy.signer(at: Time.utc(2028, 1, 1)) }
      .to raise_error(NextGraph::SignedPackage::Error) do |error|
        expect(error.code).to eq("mxg:package/no-signing-key")
      end
  end

  it "verifies package integrity without a trust policy and detects tampering" do
    Dir.mktmpdir("mxg-package-integrity") do |tmp|
      dir = File.join(tmp, "package")
      build_package(dir, File.join(tmp, "trust.yaml"), signer: signer)
      integrity = described_class.verify_integrity(dir)
      expect(integrity).to be_valid
      expect(integrity.signature.key_id).to eq("k1")

      File.write(File.join(dir, "a.txt"), "tampered")
      tampered = described_class.verify_integrity(dir)
      expect(tampered).to be_failed
      expect(tampered.errors.map(&:code))
        .to include("mxg:package/entry-digest-mismatch")

      envelope = File.join(dir, described_class::ENVELOPE_FILENAME)
      File.write(envelope, "{not json")
      malformed = described_class.verify_integrity(dir)
      expect(malformed).to be_failed
      expect(malformed.errors.map(&:code))
        .to include("mxg:package/envelope-malformed")
    end
  end
end
