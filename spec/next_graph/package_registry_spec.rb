# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "json"

RSpec.describe NextGraph::PackageRegistry do
  def build_package(dir, id:, version:, lifecycle: "active", name: nil,
                    extra: {})
    FileUtils.mkdir_p(File.join(dir, "ladl"))
    FileUtils.mkdir_p(File.join(dir, "outputs", "site"))
    File.write(File.join(dir, "ladl", "#{id}.lml"), "label style\n")
    File.write(File.join(dir, "outputs", "site", "site.yaml"),
               "base_url: https://example.org/#{id}\n")
    package = NextGraph::FlavorPackage.new(
      schema_version: "1",
      id: id,
      version: version,
      name: name || id.upcase,
      authors: ["Metanorma"],
      license: "CC0",
      lifecycle: lifecycle,
      capabilities: ["metanorma"],
      declarations: NextGraph::FlavorDeclarations.new(
        ladl: "ladl", site: "outputs/site",
      ),
      provenance: NextGraph::FlavorProvenance.new(
        source: "gem", gem: "metanorma-#{id}", version: version,
        path: "data/#{id}",
      ),
    )
    File.write(File.join(dir, "flavor.yaml"), package.to_yaml)
    extra.each do |relative, content|
      path = File.join(dir, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
    dir
  end

  def hmac_policy(material: "s3cret")
    NextGraph::SignedPackage::TrustPolicy.new(
      schema_version: "1",
      require_signature: true,
      allowed_algorithms: ["hmac-sha256"],
      keys: [
        NextGraph::SignedPackage::TrustedKey.new(
          key_id: "k1", algorithm: "hmac-sha256", material: material,
          owner: "test", valid_from: "2026-01-01T00:00:00Z",
          valid_until: "2027-01-01T00:00:00Z",
        ),
      ],
    )
  end

  def sign_package(dir)
    signer = NextGraph::SignedPackage::HmacSigner.new(
      key_id: "k1", secret: "s3cret"
    )
    NextGraph::SignedPackage.sign_directory(
      dir, signer: signer, signed_at: "2026-12-30T00:00:00Z"
    )
  end

  it "publishes packages into a deterministic local index and verifies them" do
    Dir.mktmpdir("mxg-registry") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      registry = described_class.new(File.join(dir, "registry"))
      entry = registry.publish(source)

      expect(entry.id).to eq("iho")
      expect(entry.version).to eq("1.0.0")
      expect(entry.kind).to eq("flavor")
      expect(entry.lifecycle).to eq("active")
      expect(entry.name).to eq("IHO")
      expect(entry.capabilities).to eq(["metanorma"])
      expect(entry.checksum).to match(/\A[0-9a-f]{64}\z/)
      expect(entry.signed).to be(false)
      expect(entry.manifest_checksum).to be_nil
      expect(entry.path).to eq("packages/iho/1.0.0")
      expect(File.file?(registry.index_path)).to be(true)
      expect(File.file?(File.join(registry.package_dir("iho", "1.0.0"), "flavor.yaml")))
        .to be(true)
      expect(File.read(registry.index_path)).to include('"schema_version": "1"')

      # publishing the identical payload is idempotent
      index_before = File.read(registry.index_path)
      again = registry.publish(source)
      expect(again.checksum).to eq(entry.checksum)
      expect(File.read(registry.index_path)).to eq(index_before)

      # a different payload for the same version is refused
      changed = build_package(File.join(dir, "changed"), id: "iho",
                              version: "1.0.0", extra: { "extra.txt" => "x\n" })
      expect { registry.publish(changed) }
        .to raise_error(NextGraph::PackageRegistry::Error, /already published/) do |error|
        expect(error.code).to eq("mxg:registry/version-exists")
      end

      resolved = registry.resolve("iho")
      expect(resolved.id).to eq("iho")
      expect(resolved.version).to eq("1.0.0")
      expect(resolved.manifest.name).to eq("IHO")
      expect(resolved.root).to eq(registry.package_dir("iho", "1.0.0"))

      verification = registry.verify("iho")
      expect(verification).to be_valid
      expect(verification.checksum_verified?).to be(true)
      expect(verification.actual_checksum).to eq(entry.checksum)
      expect(verification.diagnostics).to eq([])

      # tampering the stored payload fails verification
      File.write(File.join(registry.package_dir("iho", "1.0.0"),
                           "ladl", "iho.lml"), "tampered\n")
      failed = registry.verify("iho")
      expect(failed).not_to be_valid
      expect(failed.errors.map(&:code)).to include("mxg:registry/checksum-mismatch")

      audit = registry.audit
      expect(audit.verified?).to be(false)
      expect(audit.summary).to include(
        "total" => 1, "verified" => 0, "failed" => 1
      )
      expect(audit.packages.first.issues).to include("mxg:registry/checksum-mismatch")
      provenance = registry.provenance("iho")
      expect(provenance.verified).to be(false)
      expect(provenance.source_gem).to eq("metanorma-iho")
      expect(provenance.source_version).to eq("1.0.0")
      expect(provenance.files.map(&:path)).to include(
        "flavor.yaml", "ladl/iho.lml", "outputs/site/site.yaml"
      )
    end
  end

  it "orders the index deterministically regardless of publish order" do
    Dir.mktmpdir("mxg-registry") do |dir|
      iho = build_package(File.join(dir, "src-iho"), id: "iho", version: "1.0.0")
      elf = build_package(File.join(dir, "src-elf"), id: "elf", version: "2.0.0")
      first = described_class.new(File.join(dir, "first"))
      first.publish(iho)
      first.publish(elf, kind: "taste")
      second = described_class.new(File.join(dir, "second"))
      second.publish(elf, kind: "taste")
      second.publish(iho)

      expect(File.read(first.index_path)).to eq(File.read(second.index_path))
      expect(first.index.packages.map(&:id)).to eq(%w[elf iho])
      expect(first.releases("iho").map(&:version)).to eq(["1.0.0"])
    end
  end

  it "resolves latest, prerelease, deprecated and constrained versions" do
    Dir.mktmpdir("mxg-registry") do |dir|
      registry = described_class.new(File.join(dir, "registry"))
      {
        "1.0.0" => "active",
        "1.1.0" => "active",
        "2.0.0-rc.1" => "active",
        "1.2.0" => "deprecated",
      }.each do |version, lifecycle|
        source = build_package(File.join(dir, "src-#{version}"),
                               id: "iho", version: version,
                               lifecycle: lifecycle)
        registry.publish(source)
      end

      expect(registry.resolve("iho").version).to eq("1.1.0")
      expect(registry.resolve("iho", allow_deprecated: true).version).to eq("1.2.0")
      expect(registry.resolve("iho", include_prerelease: true).version)
        .to eq("2.0.0-rc.1")
      expect(registry.resolve("iho", version: "1.2.0").version).to eq("1.2.0")
      expect(registry.resolve("iho", version: "2.0.0-rc.1").version)
        .to eq("2.0.0-rc.1")
      expect(registry.resolve("iho", version: "^1.0.0").version).to eq("1.1.0")
      expect(registry.resolve("iho", version: "~1.0.0").version).to eq("1.0.0")
      expect(registry.resolve("iho", version: ">=1.1.0",
                              allow_deprecated: true).version).to eq("1.2.0")

      expect { registry.resolve("missing") }
        .to raise_error(NextGraph::PackageRegistry::Error, /not in the registry/)
      expect { registry.resolve("iho", version: "9.9.9") }
        .to raise_error(NextGraph::PackageRegistry::Error, /no version/)
      expect { registry.resolve("iho", version: "^3.0.0") }
        .to raise_error(NextGraph::PackageRegistry::Error, /no version matching/)

      audit = registry.audit
      expect(audit.verified?).to be(true)
      expect(audit.summary).to include(
        "total" => 4, "verified" => 4, "deprecated" => 1, "prerelease" => 1
      )
      entry = audit.packages.find { |item| item.version == "2.0.0-rc.1" }
      expect(entry.prerelease).to be(true)
      expect(entry.deprecated).to be(false)
    end
  end

  it "registers prebuilt entries and validates the declared checksum" do
    Dir.mktmpdir("mxg-registry") do |dir|
      payload = File.join(dir, "payload")
      FileUtils.mkdir_p(payload)
      File.write(File.join(payload, "data.yaml"), "value: 1\n")
      checksum = NextGraph::GraphCanonical.directory_sha256(payload)
      registry = described_class.new(File.join(dir, "registry"))

      entry = NextGraph::PackageRegistry::PackageRelease.new(
        id: "demo", version: "0.1.0", kind: "data",
        lifecycle: "active", checksum: checksum,
      )
      registered = registry.register(entry, payload_dir: payload)
      expect(registered.checksum).to eq(checksum)
      expect(registered.path).to eq("packages/demo/0.1.0")
      expect(registered.kind).to eq("data")
      expect(registry.resolve("demo").version).to eq("0.1.0")
      expect(registry.verify("demo")).to be_valid

      wrong = NextGraph::PackageRegistry::PackageRelease.new(
        id: "other", version: "0.1.0", kind: "data",
        checksum: "0" * 64,
      )
      expect { registry.register(wrong, payload_dir: payload) }
        .to raise_error(NextGraph::PackageRegistry::Error, /does not match payload/) do |error|
        expect(error.code).to eq("mxg:registry/checksum-mismatch")
      end
    end
  end

  it "verifies signed packages with a trust policy and records the manifest digest" do
    Dir.mktmpdir("mxg-registry") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      signed = sign_package(source)
      policy = hmac_policy
      registry = described_class.new(File.join(dir, "registry"))
      entry = registry.publish(source, trust_policy: policy)

      expect(entry.signed).to be(true)
      expect(entry.manifest_checksum).to eq(signed.manifest.digest)
      verification = registry.verify("iho", trust_policy: policy)
      expect(verification).to be_valid
      expect(verification.signed?).to be(true)
      expect(verification.signature_verified?).to be(true)

      untrusted = registry.verify("iho", trust_policy: hmac_policy(material: "wrong"))
      expect(untrusted).not_to be_valid
      expect(untrusted.errors.map(&:code)).to include("mxg:package/signature-invalid")

      audit = registry.audit(trust_policy: policy)
      expect(audit.summary).to include("signed" => 1, "verified" => 1)
      expect(audit.packages.first.signature_verified).to be(true)
      provenance = registry.provenance("iho")
      expect(provenance.signed).to be(true)
      expect(provenance.manifest_checksum).to eq(signed.manifest.digest)

      # tampering the payload fails both checksum and signature verification
      File.write(File.join(registry.package_dir("iho", "1.0.0"),
                           "ladl", "iho.lml"), "tampered\n")
      tampered = registry.verify("iho", trust_policy: policy)
      expect(tampered).not_to be_valid
      expect(tampered.errors.map(&:code)).to include(
        "mxg:registry/checksum-mismatch",
        "mxg:package/entry-digest-mismatch",
      )
      provenance_after = registry.provenance("iho")
      expect(provenance_after.verified).to be(false)

      # publishing an unsigned package under a required-signature policy fails
      unsigned = build_package(File.join(dir, "unsigned"), id: "iho",
                               version: "2.0.0")
      expect { registry.publish(unsigned, trust_policy: policy) }
        .to raise_error(NextGraph::PackageRegistry::Error, /signature verification/)
    end
  end

  it "writes a lockfile and resolves the locked packages offline" do
    Dir.mktmpdir("mxg-registry") do |dir|
      registry = described_class.new(File.join(dir, "registry"))
      registry.publish(build_package(File.join(dir, "src-iho-1.0"), id: "iho",
                                     version: "1.0.0"))
      registry.publish(build_package(File.join(dir, "src-iho-1.1"), id: "iho",
                                     version: "1.1.0"))
      registry.publish(build_package(File.join(dir, "src-elf"), id: "elf",
                                     version: "2.0.0"), kind: "taste")

      lock_path = File.join(dir, "mxg-lock.json")
      lock = registry.write_lock(
        lock_path, ids: %w[iho elf], constraints: { "iho" => "^1.0.0" }
      )
      expect(lock.packages.map { |item| [item.id, item.version] })
        .to eq([["elf", "2.0.0"], ["iho", "1.1.0"]])
      expect(lock.packages.all? { |item| item.checksum.match?(/\A[0-9a-f]{64}\z/) })
        .to be(true)
      expect(File.read(lock_path)).to include('"version": "1.1.0"')

      first_lock = File.read(lock_path)
      registry.write_lock(lock_path, ids: %w[iho elf],
                          constraints: { "iho" => "^1.0.0" })
      expect(File.read(lock_path)).to eq(first_lock)

      # offline: copy only the payload store, with no registry index
      offline_root = File.join(dir, "offline")
      FileUtils.mkdir_p(offline_root)
      FileUtils.cp_r(File.join(registry.root, "packages"), offline_root)
      offline = described_class.new(offline_root)
      expect(File.file?(offline.index_path)).to be(false)
      resolved = offline.resolve_lock(lock_path)
      expect(resolved.map { |item| [item.id, item.version] })
        .to eq([["elf", "2.0.0"], ["iho", "1.1.0"]])
      expect(resolved.find { |item| item.id == "iho" }.manifest.name).to eq("IHO")

      # tampering the offline payload fails lock resolution
      File.write(File.join(offline_root, "packages", "iho", "1.1.0",
                           "ladl", "iho.lml"), "tampered\n")
      expect { offline.resolve_lock(lock_path) }
        .to raise_error(NextGraph::PackageRegistry::Error, /lockfile verification failed/) do |error|
        expect(error.diagnostics.map(&:code)).to include("mxg:registry/checksum-mismatch")
      end

      # verified lock resolution succeeds in the online registry
      expect(registry.resolve_lock(lock_path).size).to eq(2)

      # a tampered registry payload fails locking before the lock is written
      File.write(File.join(registry.package_dir("iho", "1.0.0"),
                           "ladl", "iho.lml"), "tampered\n")
      bad_lock = File.join(dir, "bad-lock.json")
      expect { registry.write_lock(bad_lock, ids: %w[iho],
                                   constraints: { "iho" => "1.0.0" }) }
        .to raise_error(NextGraph::PackageRegistry::Error, /failed verification/)
      expect(File.file?(bad_lock)).to be(false)
    end
  end

  it "reports manifest mismatches, tampered envelopes and missing envelopes" do
    Dir.mktmpdir("mxg-registry-manifest") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      signed = sign_package(source)
      policy = hmac_policy
      registry = described_class.new(File.join(dir, "registry"))
      entry = registry.publish(source, trust_policy: policy)

      mutated = NextGraph::PackageRegistry::PackageRelease.new(
        id: entry.id, version: entry.version, kind: entry.kind,
        name: entry.name, lifecycle: entry.lifecycle,
        capabilities: entry.capabilities,
        checksum_algorithm: entry.checksum_algorithm,
        checksum: entry.checksum, manifest_checksum: "0" * 64,
        signed: entry.signed, path: entry.path,
      )
      mismatch = registry.verify(mutated)
      expect(mismatch).not_to be_valid
      expect(mismatch.errors.map(&:code))
        .to include("mxg:registry/manifest-mismatch")

      envelope_path = File.join(
        registry.package_dir("iho", "1.0.0"), "mxg-package.json"
      )
      envelope = JSON.parse(File.read(envelope_path))
      expect(envelope.dig("manifest", "payload_sha256"))
        .to eq(signed.manifest.payload_sha256)
      envelope["signature"]["value"] = "0" * 64
      File.write(envelope_path, JSON.pretty_generate(envelope))
      tampered = registry.verify("iho", trust_policy: policy)
      expect(tampered).not_to be_valid
      expect(tampered.errors.map(&:code)).to include(
        "mxg:registry/checksum-mismatch", "mxg:package/signature-invalid"
      )

      unsigned_payload = build_package(File.join(dir, "unsigned"), id: "other",
                                       version: "1.0.0")
      other = described_class.new(File.join(dir, "other-registry"))
      ghost = NextGraph::PackageRegistry::PackageRelease.new(
        id: "other", version: "1.0.0", kind: "flavor",
        signed: true, manifest_checksum: "0" * 64,
      )
      other.register(ghost, payload_dir: unsigned_payload)
      missing = other.verify("other")
      expect(missing).not_to be_valid
      expect(missing.errors.map(&:code))
        .to include("mxg:registry/envelope-missing")
    end
  end

  it "refuses resolution when only prerelease or deprecated versions exist" do
    Dir.mktmpdir("mxg-registry-eligibility") do |dir|
      prerelease = described_class.new(File.join(dir, "prerelease"))
      prerelease.publish(build_package(File.join(dir, "src-pre"), id: "pre",
                                       version: "1.0.0-rc.1"))
      expect { prerelease.resolve("pre") }
        .to raise_error(NextGraph::PackageRegistry::Error, /no eligible version/)
      expect(prerelease.resolve("pre", include_prerelease: true).version)
        .to eq("1.0.0-rc.1")

      deprecated = described_class.new(File.join(dir, "deprecated"))
      deprecated.publish(build_package(File.join(dir, "src-dep"), id: "dep",
                                       version: "1.0.0", lifecycle: "deprecated"))
      expect { deprecated.resolve("dep") }
        .to raise_error(NextGraph::PackageRegistry::Error, /no eligible version/)
      expect(deprecated.resolve("dep", allow_deprecated: true).version)
        .to eq("1.0.0")
    end
  end

  it "audits lifecycle, signatures and provenance with deterministic reports" do
    Dir.mktmpdir("mxg-registry-audit") do |dir|
      registry = described_class.new(File.join(dir, "registry"))
      signed_source = build_package(File.join(dir, "signed"), id: "iho",
                                    version: "1.0.0")
      sign_package(signed_source)
      registry.publish(signed_source, trust_policy: hmac_policy)
      registry.publish(build_package(File.join(dir, "v1-1"), id: "iho",
                                     version: "1.1.0"))
      registry.publish(build_package(File.join(dir, "v1-2"), id: "iho",
                                     version: "1.2.0", lifecycle: "deprecated"))
      registry.publish(build_package(File.join(dir, "v2-rc"), id: "iho",
                                     version: "2.0.0-rc.1"))
      File.write(File.join(registry.package_dir("iho", "1.1.0"),
                           "ladl", "iho.lml"), "tampered\n")

      audit = registry.audit
      expect(audit.verified?).to be(false)
      expect(audit.summary).to include(
        "total" => 4, "verified" => 3, "failed" => 1,
        "signed" => 1, "deprecated" => 1, "prerelease" => 1
      )
      failed = audit.packages.find { |item| item.version == "1.1.0" }
      expect(failed.verified?).to be(false)
      expect(failed.issues).to include("mxg:registry/checksum-mismatch")
      signed_row = audit.packages.find { |item| item.version == "1.0.0" }
      expect(signed_row.signed).to be(true)
      expect(signed_row.signature_verified).to be_nil
      expect(audit.packages.find { |item| item.version == "1.2.0" }.deprecated)
        .to be(true)
      expect(audit.packages.find { |item| item.version == "2.0.0-rc.1" }.prerelease)
        .to be(true)

      audit_json = audit.to_json
      expect(JSON.parse(audit_json)["packages"].size).to eq(4)
      expect(JSON.parse(audit.report.to_json)["summary"])
        .to include("total" => 4, "failed" => 1)
      expect(audit.to_json).to eq(audit_json)
      roundtrip = NextGraph::PackageRegistry::AuditReport.from_json(audit_json)
      expect(roundtrip.summary).to eq(audit.summary)
      expect(JSON.parse(audit.report.to_json)["packages"].size).to eq(4)

      provenance = registry.provenance("iho", version: "1.0.0")
      expect(provenance.verified).to be(true)
      expect(provenance.signed).to be(true)
      expect(provenance.manifest_checksum).to match(/\A[0-9a-f]{64}\z/)
      expect(provenance.source_gem).to eq("metanorma-iho")
      report = provenance.report
      report["files"].each do |file|
        path = File.join(registry.package_dir("iho", "1.0.0"), file["path"])
        expect(NextGraph::GraphCanonical.file_sha256(path)).to eq(file["sha256"])
        expect(File.size(path)).to eq(file["bytes"])
      end
      provenance_roundtrip =
        NextGraph::PackageRegistry::PackageProvenance.from_json(provenance.to_json)
      expect(provenance_roundtrip.report).to eq(report)

      tampered_provenance = registry.provenance("iho", version: "1.1.0")
      expect(tampered_provenance.verified).to be(false)
    end
  end

  it "locks signed packages and resolves them offline with the trust policy" do
    Dir.mktmpdir("mxg-registry-signed-lock") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      sign_package(source)
      policy = hmac_policy
      registry = described_class.new(File.join(dir, "registry"))
      entry = registry.publish(source, trust_policy: policy)
      lock_path = File.join(dir, "mxg-lock.json")
      lock = registry.write_lock(lock_path, ids: ["iho"], trust_policy: policy)
      expect(lock.packages.first.signed).to be(true)
      expect(lock.packages.first.manifest_checksum).to eq(entry.manifest_checksum)

      offline_root = File.join(dir, "offline")
      FileUtils.mkdir_p(offline_root)
      FileUtils.cp_r(File.join(registry.root, "packages"), offline_root)
      offline = described_class.new(offline_root)
      resolved = offline.resolve_lock(lock_path, trust_policy: policy)
      expect(resolved.size).to eq(1)
      expect(offline.verify(resolved.first.entry, trust_policy: policy))
        .to be_valid
      expect(offline.verify(resolved.first.entry,
                            trust_policy: hmac_policy(material: "wrong")))
        .not_to be_valid

      # lock manifest and checksum mismatches fail resolution
      bad_manifest_lock = NextGraph::PackageRegistry::PackageLock.new(
        schema_version: "1",
        packages: [NextGraph::PackageRegistry::LockedPackage.new(
          id: "iho", version: "1.0.0", kind: "flavor",
          lifecycle: "active", checksum_algorithm: "sha256",
          checksum: entry.checksum, manifest_checksum: "0" * 64,
          signed: true, path: "packages/iho/1.0.0",
        )],
      )
      bad_manifest_path = File.join(dir, "bad-manifest-lock.json")
      File.write(bad_manifest_path, bad_manifest_lock.to_json)
      expect { offline.resolve_lock(bad_manifest_path) }
        .to raise_error(NextGraph::PackageRegistry::Error, /lockfile verification failed/) do |error|
        expect(error.diagnostics.map(&:code))
          .to include("mxg:registry/manifest-mismatch")
      end
      bad_checksum_lock = NextGraph::PackageRegistry::PackageLock.new(
        schema_version: "1",
        packages: [NextGraph::PackageRegistry::LockedPackage.new(
          id: "iho", version: "1.0.0", kind: "flavor",
          lifecycle: "active", checksum_algorithm: "sha256",
          checksum: "0" * 64, manifest_checksum: entry.manifest_checksum,
          signed: true, path: "packages/iho/1.0.0",
        )],
      )
      bad_checksum_path = File.join(dir, "bad-checksum-lock.json")
      File.write(bad_checksum_path, bad_checksum_lock.to_json)
      expect { offline.resolve_lock(bad_checksum_path) }
        .to raise_error(NextGraph::PackageRegistry::Error, /lockfile verification failed/) do |error|
        expect(error.diagnostics.map(&:code))
          .to include("mxg:registry/checksum-mismatch")
      end

      # tampering the signed envelope in the offline store fails lock resolution
      envelope_path = File.join(offline_root, "packages", "iho", "1.0.0",
                                "mxg-package.json")
      envelope = JSON.parse(File.read(envelope_path))
      envelope["signature"]["value"] = "0" * 64
      File.write(envelope_path, JSON.pretty_generate(envelope))
      expect { offline.resolve_lock(lock_path, trust_policy: policy) }
        .to raise_error(NextGraph::PackageRegistry::Error, /lockfile verification failed/) do |error|
        expect(error.diagnostics.map(&:code))
          .to include("mxg:package/signature-invalid")
      end

      # a lock whose payload is absent fails with payload-missing
      empty = described_class.new(File.join(dir, "empty-offline"))
      expect { empty.resolve_lock(lock_path) }
        .to raise_error(NextGraph::PackageRegistry::Error, /lockfile verification failed/) do |error|
        expect(error.diagnostics.map(&:code))
          .to include("mxg:registry/payload-missing")
      end
    end
  end

  it "detects signed payloads through register" do
    Dir.mktmpdir("mxg-registry-register-signed") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      signed = sign_package(source)
      registry = described_class.new(File.join(dir, "registry"))
      entry = NextGraph::PackageRegistry::PackageRelease.new(
        id: "iho", version: "1.0.0", kind: "flavor", lifecycle: "active",
      )
      registered = registry.register(entry, payload_dir: source,
                                            trust_policy: hmac_policy)
      expect(registered.signed).to be(true)
      expect(registered.manifest_checksum).to eq(signed.manifest.digest)
      expect(registry.verify("iho", trust_policy: hmac_policy)).to be_valid
    end
  end
end
