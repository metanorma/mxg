# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::RegistryCommand do
  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def build_package(dir, id:, version:)
    FileUtils.mkdir_p(File.join(dir, "ladl"))
    FileUtils.mkdir_p(File.join(dir, "outputs", "site"))
    File.write(File.join(dir, "ladl", "#{id}.lml"), "label style\n")
    File.write(File.join(dir, "outputs", "site", "site.yaml"),
               "base_url: https://example.org/#{id}\n")
    package = NextGraph::FlavorPackage.new(
      schema_version: "1",
      id: id,
      version: version,
      name: id.upcase,
      authors: ["Metanorma"],
      license: "CC0",
      lifecycle: "active",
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

  # run a CLI command in-process, capturing stdout; returns [output, error]
  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  it "publishes, resolves, verifies, locks and audits a package" do
    Dir.mktmpdir("mxg-registry-cli") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      root = File.join(dir, "registry")

      output, error = run_cli("registry", "publish", "--root", root, "--json",
                              source)
      expect(error).to be_nil
      published = JSON.parse(output)
      expect(published).to include(
        "id" => "iho", "version" => "1.0.0", "kind" => "flavor"
      )
      expect(published["checksum"]).to match(/\A[0-9a-f]{64}\z/)

      output, error = run_cli("registry", "resolve", "--root", root, "--json",
                              "--version", "^1.0.0", "iho")
      expect(error).to be_nil
      resolved = JSON.parse(output)
      expect(resolved).to include(
        "id" => "iho", "version" => "1.0.0", "kind" => "flavor"
      )
      expect(resolved["root"]).to eq(
        File.join(File.expand_path(root), "packages", "iho", "1.0.0")
      )

      output, error = run_cli("registry", "verify", "--root", root, "--json",
                              "iho", "1.0.0")
      expect(error).to be_nil
      verification = JSON.parse(output)
      expect(verification).to include(
        "id" => "iho", "version" => "1.0.0", "valid" => true,
        "checksum_verified" => true
      )

      lock_path = File.join(dir, "mxg-lock.json")
      output, error = run_cli("registry", "lock", "--root", root, "--json",
                              "--output", lock_path,
                              "--constraint", "iho=^1.0.0")
      expect(error).to be_nil
      lock_report = JSON.parse(output)
      expect(lock_report["packages"].map { |item| item["id"] }).to eq(["iho"])
      expect(NextGraph::PackageRegistry.new(root).read_lock(lock_path).ids)
        .to eq(["iho"])

      output, error = run_cli("registry", "audit", "--root", root, "--json")
      expect(error).to be_nil
      audit = JSON.parse(output)
      expect(audit["summary"]).to include(
        "total" => 1, "verified" => 1, "failed" => 0, "signed" => 0
      )
      expect(audit["packages"].first).to include(
        "id" => "iho", "version" => "1.0.0", "verified" => true
      )

      # text output
      output, error = run_cli("registry", "publish", "--root", root, source)
      expect(error).to be_nil
      expect(output).to include("published iho@1.0.0")
      output, error = run_cli("registry", "verify", "--root", root, "iho")
      expect(error).to be_nil
      expect(output).to include("iho@1.0.0: ok")
      output, error = run_cli("registry", "audit", "--root", root)
      expect(error).to be_nil
      expect(output).to include("audit: 1/1 verified")
    end
  end

  it "verifies signed packages with a trust policy" do
    Dir.mktmpdir("mxg-registry-cli-signed") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      signer = NextGraph::SignedPackage::HmacSigner.new(
        key_id: "k1", secret: "s3cret"
      )
      NextGraph::SignedPackage.sign_directory(
        source, signer: signer, signed_at: "2026-12-30T00:00:00Z"
      )
      policy_path = write_file(dir, "trust-policy.yml",
                               hmac_policy.to_yaml)
      root = File.join(dir, "registry")

      output, error = run_cli("registry", "publish", "--root", root,
                              "--trust-policy", policy_path, "--json", source)
      expect(error).to be_nil
      expect(JSON.parse(output)["signed"]).to be(true)

      output, error = run_cli("registry", "verify", "--root", root,
                              "--trust-policy", policy_path, "--json", "iho")
      expect(error).to be_nil
      verification = JSON.parse(output)
      expect(verification).to include(
        "valid" => true, "signed" => true, "signature_verified" => true
      )

      wrong_policy = write_file(dir, "wrong-policy.yml",
                                hmac_policy(material: "wrong").to_yaml)
      output, error = run_cli("registry", "verify", "--root", root,
                              "--trust-policy", wrong_policy, "--json", "iho")
      expect(error).to be_a(NextGraph::PackageRegistry::Error)
      expect(JSON.parse(output)["valid"]).to be(false)
      expect(error.diagnostics.map(&:code))
        .to include("mxg:package/signature-invalid")
    end
  end

  it "fails verify and audit when a stored payload was tampered with" do
    Dir.mktmpdir("mxg-registry-cli-tamper") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho", version: "1.0.0")
      root = File.join(dir, "registry")
      run_cli("registry", "publish", "--root", root, source)
      File.write(File.join(root, "packages", "iho", "1.0.0", "ladl", "iho.lml"),
                 "tampered\n")

      output, error = run_cli("registry", "verify", "--root", root, "--json",
                              "iho")
      expect(error).to be_a(NextGraph::PackageRegistry::Error)
      expect(error.code).to eq("mxg:registry/checksum-mismatch")
      expect(error.diagnostics.map(&:code))
        .to include("mxg:registry/checksum-mismatch")
      expect(JSON.parse(output)["valid"]).to be(false)

      output, error = run_cli("registry", "audit", "--root", root, "--json")
      expect(error).to be_a(NextGraph::PackageRegistry::Error)
      expect(error.message).to include("audit found 1 failing package")
      expect(JSON.parse(output)["summary"]).to include(
        "total" => 1, "verified" => 0, "failed" => 1
      )
    end
  end
end
