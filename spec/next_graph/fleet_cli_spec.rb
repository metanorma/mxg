# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::FleetCommand do
  let(:fixture_root) { File.join(__dir__, "fixtures", "fleet_conversion") }
  let(:flavors_root) { File.join(fixture_root, "flavors") }
  let(:samples_root) { File.join(fixture_root, "samples") }

  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def trust_policy(material: "fleet-secret")
    NextGraph::SignedPackage::TrustPolicy.new(
      schema_version: "1",
      require_signature: true,
      allowed_algorithms: ["hmac-sha256"],
      keys: [
        NextGraph::SignedPackage::TrustedKey.new(
          key_id: "fleet-key", algorithm: "hmac-sha256",
          material: material, owner: "fleet-cli",
          valid_from: "2026-01-01T00:00:00Z",
          valid_until: "2027-12-31T00:00:00Z",
        ),
      ],
    )
  end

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

  def root_args
    ["--flavors-root", flavors_root, "--samples-root", samples_root]
  end

  it "plans the fleet discovery from local roots" do
    Dir.mktmpdir("mxg-fleet-cli-plan") do |dir|
      packages_root = File.join(dir, "packages")
      output, error = run_cli(
        "fleet", "plan", *root_args, "--packages-root", packages_root, "--json",
      )
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["summary"]).to include(
        "targets" => 2, "packaged" => 2, "with_blockers" => 0,
      )
      expect(report["targets"].map { |entry| entry["id"] }).to eq(%w[iho iso])
      expect(report["targets"].first["steps"].map { |step| step["name"] })
        .to eq(NextGraph::FleetConversion::STEPS)

      output, error = run_cli(
        "fleet", "plan", *root_args, "--packages-root", packages_root,
      )
      expect(error).to be_nil
      expect(output).to include("fleet plan: 2 target(s), 2 packaged, 0 with blockers")
      expect(output).to include("iho: packaged")
    end
  end

  it "runs the conversion, signs packages, publishes them and verifies them" do
    Dir.mktmpdir("mxg-fleet-cli-run") do |dir|
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")
      registry_root = File.join(dir, "registry")
      policy = trust_policy
      policy_path = write_file(dir, "trust-policy.yml", policy.to_yaml)

      output, error = run_cli(
        "fleet", "run", *root_args,
        "--packages-root", packages_root, "--state", state_path,
        "--trust-policy", policy_path, "--sign",
        "--signed-at", "2026-12-30T00:00:00Z",
        "--registry", registry_root, "--json",
      )
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["summary"]).to include(
        "targets" => 2, "complete" => 2, "failed" => 0,
      )
      expect(report["state"]["targets"].map { |target| target["signed"] })
        .to eq([true, true])
      expect(report["published"].map { |entry| entry["id"] })
        .to eq(%w[iho iso])
      expect(report["published"].map { |entry| entry["signed"] })
        .to eq([true, true])

      envelope = File.join(
        packages_root, "iho", NextGraph::SignedPackage::ENVELOPE_FILENAME,
      )
      expect(File.file?(envelope)).to be(true)
      verification = NextGraph::SignedPackage.verify(
        File.join(packages_root, "iho"), trust_policy: policy,
      )
      expect(verification).to be_valid

      registry = NextGraph::PackageRegistry.new(registry_root)
      resolved = registry.resolve("iho", version: "^1.0.0")
      expect(resolved.entry.signed).to be(true)
      released = registry.verify("iho", version: "1.0.0",
                                         trust_policy: policy)
      expect(released).to be_valid

      output, error = run_cli(
        "fleet", "verify", "--state", state_path,
        "--trust-policy", policy_path, "--json",
      )
      expect(error).to be_nil
      verification_report = JSON.parse(output)
      expect(verification_report["valid"]).to be(true)
      expect(verification_report["summary"]).to include(
        "targets" => 2, "valid" => 2, "invalid" => 0, "signed" => 2,
      )
      expect(verification_report["targets"].first)
        .to include("id" => "iho", "signed" => true, "valid" => true,
                    "key_id" => "fleet-key")

      # tampering a published payload makes verify fail
      File.write(
        File.join(packages_root, "iho", "outputs", "site", "site.yaml"),
        "tampered: true\n",
      )
      output, error = run_cli(
        "fleet", "verify", "--state", state_path,
        "--trust-policy", policy_path, "--json",
      )
      expect(error).to be_a(NextGraph::FleetConversion::Error)
      expect(error.code).to eq("mxg:fleet/verification-failed")
      failed_report = JSON.parse(output)
      expect(failed_report["valid"]).to be(false)
      iho_failed = failed_report["targets"].find { |entry| entry["id"] == "iho" }
      expect(iho_failed["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/entry-digest-mismatch")

      # a wrong trust policy fails verification
      wrong = write_file(dir, "wrong-policy.yml",
                         trust_policy(material: "wrong").to_yaml)
      _output, error = run_cli(
        "fleet", "verify", "--state", state_path,
        "--trust-policy", wrong, "--json",
      )
      expect(error).to be_a(NextGraph::FleetConversion::Error)
    end
  end

  it "reports the rollout against the flavor roster and validates the roster" do
    Dir.mktmpdir("mxg-fleet-cli-status") do |dir|
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")
      policy_path = write_file(dir, "trust-policy.yml", trust_policy.to_yaml)
      _output, error = run_cli(
        "fleet", "run", *root_args,
        "--packages-root", packages_root, "--state", state_path,
        "--trust-policy", policy_path, "--sign",
        "--signed-at", "2026-12-30T00:00:00Z", "--json",
      )
      expect(error).to be_nil

      roster_path = File.join(NextGraph::ROOT,
                              NextGraph::FlavorRoster::ROSTER_FILE)
      output, error = run_cli(
        "fleet", "status", "--state", state_path,
        "--roster", roster_path, "--json",
      )
      expect(error).to be_nil
      rollout = JSON.parse(output)
      expect(rollout["summary"]).to include(
        "roster_entries" => 36, "complete" => 2, "signed" => 2,
        "failed" => 0, "unstarted" => 34,
      )
      iho = rollout["entries"].find { |entry| entry["ref"] == "flavor:iho" }
      expect(iho).to include(
        "roster_status" => "reference", "conversion_status" => "complete",
        "complete" => true, "signed" => true,
        "signature_key_id" => "fleet-key",
      )
      iso = rollout["entries"].find { |entry| entry["ref"] == "flavor:iso" }
      expect(iso).to include(
        "roster_status" => "in_progress", "conversion_status" => "complete",
        "complete" => true, "signed" => true,
      )
      taste = rollout["entries"].find { |entry| entry["ref"] == "taste:wmo" }
      expect(taste).to include("conversion_status" => nil,
                               "complete" => false, "signed" => false)

      output, error = run_cli(
        "fleet", "status", "--state", state_path, "--roster", roster_path,
      )
      expect(error).to be_nil
      expect(output).to include(
        "fleet rollout: 2/36 complete, 2 signed, 0 failed, 34 unstarted",
      )
      expect(output).to include("flavor:iho: complete signed")

      output, error = run_cli("fleet", "roster", "--json")
      expect(error).to be_nil
      roster = JSON.parse(output)
      expect(roster["valid"]).to be(true)
      expect(roster["summary"]).to include(
        "entries" => 36, "flavors" => 25, "tastes" => 11,
        "reference" => 1, "in_progress" => 2, "planned" => 33,
      )

      output, error = run_cli("fleet", "roster", "--state", state_path)
      expect(error).to be_nil
      expect(output).to include("rollout: 2/36 complete, 2 signed")
    end
  end

  it "reports an unsigned package and missing inputs with typed errors" do
    Dir.mktmpdir("mxg-fleet-cli-unsigned") do |dir|
      packages_root = File.join(dir, "packages")
      state_path = File.join(dir, "state.json")
      _output, error = run_cli(
        "fleet", "run", *root_args,
        "--packages-root", packages_root, "--state", state_path, "--json",
      )
      expect(error).to be_nil

      output, error = run_cli(
        "fleet", "verify", "--state", state_path, "--json",
      )
      expect(error).to be_a(NextGraph::FleetConversion::Error)
      expect(JSON.parse(output)["targets"].first["diagnostics"]
        .map { |item| item["code"] }).to include("mxg:fleet/unsigned")

      _output, error = run_cli("fleet", "plan")
      expect(error).to be_a(NextGraph::FleetConversion::Error)
      expect(error.code).to eq("mxg:fleet/missing-input")

      _output, error = run_cli(
        "fleet", "run", *root_args, "--packages-root", packages_root,
        "--state", state_path, "--sign",
      )
      expect(error).to be_a(NextGraph::FleetConversion::Error)
      expect(error.code).to eq("mxg:fleet/missing-trust-policy")
    end
  end
end
