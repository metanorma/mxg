# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

RSpec.describe "TypeScript package verification and registry resolution (#49/#50)" do
  let(:collection) { Metanorma::Document::Collection }
  let(:package_ts) do
    File.join(NextGraph::TsBindings::DEFAULT_OUT_DIR, "package.ts")
  end

  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def trust_policy(material: "s3cret", key_id: "k1", revoked: false,
                   valid_from: "2026-01-01T00:00:00Z",
                   valid_until: "2027-12-31T00:00:00Z")
    NextGraph::SignedPackage::TrustPolicy.new(
      schema_version: "1",
      require_signature: true,
      allowed_algorithms: ["hmac-sha256"],
      keys: [
        NextGraph::SignedPackage::TrustedKey.new(
          key_id: key_id, algorithm: "hmac-sha256", material: material,
          owner: "ts-package-test", revoked: revoked,
          valid_from: valid_from, valid_until: valid_until,
        ),
      ],
    )
  end

  def signer(key_id: "k1", secret: "s3cret")
    NextGraph::SignedPackage::HmacSigner.new(key_id: key_id, secret: secret)
  end

  def policy_json(policy, path)
    File.write(path, JSON.generate(NextGraph::GraphCanonical.value(policy.to_hash)))
    path
  end

  def build_package(dir, id:, version:, policy: trust_policy,
                    signed_at: "2027-01-01T00:00:00Z", envelope: true)
    write_file(dir, "ladl/#{id}_label_style.lml", "label style\n")
    FileUtils.mkdir_p(File.join(dir, "assets"))
    File.binwrite(File.join(dir, "assets", "logo.png"),
                  "\x89PNG\r\n\x1a\n\x00\xff".b)
    if envelope
      NextGraph::SignedPackage.sign_directory(
        dir, signer: signer, package_id: "#{id}@#{version}",
        signed_at: signed_at,
      )
    end
    dir
  end

  def publish_version(registry, dir, id:, version:, policy: trust_policy,
                      lifecycle: "active")
    registry.publish(dir, id: id, version: version, kind: "flavor",
                          lifecycle: lifecycle, trust_policy: policy)
  end

  # run a Node ESM snippet with the generated package module as argv[1]
  def node_eval(source, *args)
    script = <<~JS
      import { pathToFileURL } from "node:url";
      const pkg = await import(pathToFileURL(process.argv[1]).href);
      #{source}
    JS
    stdout, stderr, status = Open3.capture3(
      "node", "--input-type=module", "-e", script, package_ts, *args,
    )
    raise "node package runtime failed: #{stderr}" unless status.success?

    JSON.parse(stdout)
  end

  def node_cli(*args)
    cli = File.join(NextGraph::TsBindings::DEFAULT_OUT_DIR, "package_cli.ts")
    stdout, stderr, status = Open3.capture3("node", cli, *args)
    [JSON.parse(stdout), status.exitstatus, stderr]
  end

  it "verifies a Ruby-signed package in TypeScript with matching digests" do
    Dir.mktmpdir("mxg-ts-package") do |dir|
      package_dir = build_package(File.join(dir, "package"),
                                  id: "iho", version: "1.0.0")
      policy = trust_policy
      policy_path = policy_json(policy, File.join(dir, "policy.json"))

      result = node_eval(<<~JS, policy_path, package_dir)
        import { readFileSync } from "node:fs";
        const policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
        process.stdout.write(JSON.stringify(pkg.verifyPackage(process.argv[3], policy)));
      JS

      ruby = NextGraph::SignedPackage.load(package_dir, trust_policy: policy)
      expect(result["valid"]).to be(true)
      expect(result["signed"]).to be(true)
      expect(result["package_id"]).to eq("iho@1.0.0")
      expect(result["key_id"]).to eq("k1")
      expect(result["algorithm"]).to eq("hmac-sha256")
      expect(result["signed_at"]).to eq("2027-01-01T00:00:00Z")
      expect(result["diagnostics"]).to eq([])
      expect(result["manifest_digest"]).to eq(ruby.manifest.digest)
      expect(result["payload_sha256"]).to eq(ruby.manifest.payload_sha256)
      expect(result["root"]).to eq(File.expand_path(package_dir))
    end
  end

  it "rejects tampered, unsigned, wrong-key, revoked and expired packages" do
    Dir.mktmpdir("mxg-ts-package-invalid") do |dir|
      package_dir = build_package(File.join(dir, "package"),
                                  id: "iho", version: "1.0.0")
      good_policy = policy_json(trust_policy, File.join(dir, "good.json"))
      wrong_key = policy_json(trust_policy(material: "wrong"),
                              File.join(dir, "wrong-key.json"))
      unknown_key = policy_json(trust_policy(key_id: "other"),
                                File.join(dir, "unknown-key.json"))
      revoked = policy_json(trust_policy(revoked: true),
                            File.join(dir, "revoked.json"))
      expired = policy_json(
        trust_policy(valid_until: "2026-06-01T00:00:00Z"),
        File.join(dir, "expired.json"),
      )
      unsigned_dir = build_package(File.join(dir, "unsigned"),
                                   id: "iho", version: "1.0.0",
                                   envelope: false)
      tampered_dir = File.join(dir, "tampered")
      FileUtils.cp_r(package_dir, tampered_dir)
      File.write(File.join(tampered_dir, "ladl", "iho_label_style.lml"),
                 "tampered\n")
      envelope_dir = File.join(dir, "envelope")
      FileUtils.cp_r(package_dir, envelope_dir)
      envelope_path = File.join(
        envelope_dir, NextGraph::SignedPackage::ENVELOPE_FILENAME,
      )
      envelope = JSON.parse(File.read(envelope_path))
      envelope["signature"]["value"] = "0" * 64
      File.write(envelope_path, JSON.generate(envelope))

      verify = lambda do |policy_path, target|
        node_eval(<<~JS, policy_path, target)
          import { readFileSync } from "node:fs";
          const policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
          process.stdout.write(JSON.stringify(pkg.verifyPackage(process.argv[3], policy)));
        JS
      end

      wrong = verify.call(wrong_key, package_dir)
      expect(wrong["valid"]).to be(false)
      expect(wrong["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/signature-invalid")

      unknown = verify.call(unknown_key, package_dir)
      expect(unknown["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/unknown-key")

      revoked_result = verify.call(revoked, package_dir)
      expect(revoked_result["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/key-revoked")

      expired_result = verify.call(expired, package_dir)
      expect(expired_result["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/key-not-valid-at-signing")

      tampered = verify.call(good_policy, tampered_dir)
      expect(tampered["valid"]).to be(false)
      expect(tampered["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/entry-digest-mismatch")

      bad_envelope = verify.call(good_policy, envelope_dir)
      expect(bad_envelope["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/signature-invalid")

      unsigned = verify.call(good_policy, unsigned_dir)
      expect(unsigned["valid"]).to be(false)
      expect(unsigned["signed"]).to be(false)
      expect(unsigned["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/envelope-missing")
    end
  end

  it "resolves and verifies registry packages with version constraints" do
    Dir.mktmpdir("mxg-ts-registry") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      policy = trust_policy
      policy_path = policy_json(policy, File.join(dir, "policy.json"))
      %w[1.0.0 1.1.0 1.2.0-rc.1].each do |version|
        package = build_package(File.join(dir, "src", version),
                                id: "iho", version: version)
        publish_version(registry, package, id: "iho", version: version)
      end

      result = node_eval(<<~JS, policy_path, registry.root)
        import { readFileSync } from "node:fs";
        const policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
        const registry = process.argv[3];
        const summarize = (resolved) => ({
          id: resolved.id,
          version: resolved.version,
          root: resolved.root,
          checksum: resolved.release.checksum,
          valid: resolved.verification.valid,
          signed: resolved.verification.signed,
          key_id: resolved.verification.key_id,
          manifest_digest: resolved.verification.manifest_digest,
        });
        const latest = summarize(pkg.resolvePackage(registry, "iho", null, { trustPolicy: policy }));
        const constrained = summarize(pkg.resolvePackage(registry, "iho", "^1.0.0", { trustPolicy: policy }));
        const exact = summarize(pkg.resolvePackage(registry, "iho", "1.0.0", { trustPolicy: policy }));
        const pre = summarize(pkg.resolvePackage(registry, "iho", null, {
          trustPolicy: policy, includePrerelease: true,
        }));
        const integrityOnly = summarize(pkg.resolvePackage(registry, "iho", "1.1.0", {}));
        const error = (fn) => {
          try {
            fn();
            return null;
          } catch (problem) {
            return { code: problem.code, message: problem.message, diagnostics: problem.diagnostics };
          }
        };
        const missing = error(() => pkg.resolvePackage(registry, "missing", null, { trustPolicy: policy }));
        const noMatch = error(() => pkg.resolvePackage(registry, "iho", ">=9.0.0", { trustPolicy: policy }));
        const noVersion = error(() => pkg.resolvePackage(registry, "iho", "7.7.7", { trustPolicy: policy }));
        const notVersion = error(() => pkg.resolvePackage(registry, "iho", "foo", { trustPolicy: policy }));
        const wrongKey = error(() => pkg.resolvePackage(registry, "iho", "1.0.0", {
          trustPolicy: { ...policy, keys: [{ ...policy.keys[0], key: "wrong" }] },
        }));
        process.stdout.write(JSON.stringify({
          latest, constrained, exact, pre, integrityOnly, missing, noMatch, noVersion, notVersion, wrongKey,
        }));
      JS

      release = registry.resolve("iho", version: "1.1.0").entry
      expect(result["latest"]).to include(
        "id" => "iho", "version" => "1.1.0",
        "root" => File.join(File.expand_path(registry.root), "packages", "iho", "1.1.0"),
        "checksum" => release.checksum,
        "valid" => true, "signed" => true, "key_id" => "k1",
        "manifest_digest" => release.manifest_checksum,
      )
      expect(result["constrained"]["version"]).to eq("1.1.0")
      expect(result["exact"]["version"]).to eq("1.0.0")
      expect(result["pre"]["version"]).to eq("1.2.0-rc.1")
      expect(result["integrityOnly"]).to include(
        "version" => "1.1.0", "valid" => true, "signed" => true,
      )
      expect(result["missing"]["code"]).to eq("mxg:registry/not-found")
      expect(result["noMatch"]["code"]).to eq("mxg:registry/no-matching-version")
      expect(result["noVersion"]["code"]).to eq("mxg:registry/no-matching-version")
      expect(result["notVersion"]["code"]).to eq("mxg:registry/not-found")
      expect(result["wrongKey"]["code"]).to eq("mxg:package/signature-invalid")

      # tampering a published payload makes the directory checksum fail
      payload = File.join(registry.package_dir("iho", "1.0.0"),
                          "ladl", "iho_label_style.lml")
      File.write(payload, "tampered\n")
      tampered = node_eval(<<~JS, policy_path, registry.root)
        import { readFileSync } from "node:fs";
        const policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
        try {
          pkg.resolvePackage(process.argv[3], "iho", "1.0.0", { trustPolicy: policy });
          process.stdout.write(JSON.stringify({ code: null }));
        } catch (problem) {
          process.stdout.write(JSON.stringify({ code: problem.code, diagnostics: problem.diagnostics }));
        }
      JS
      expect(tampered["code"]).to eq("mxg:registry/checksum-mismatch")
      expect(tampered["diagnostics"].first["code"])
        .to eq("mxg:registry/checksum-mismatch")
    end
  end

  it "verifies and resolves a published living-standard edition in TypeScript" do
    Dir.mktmpdir("mxg-ts-standard") do |dir|
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      policy = trust_policy
      policy_path = policy_json(policy, File.join(dir, "policy.json"))

      snapshot = NextGraph::Agent::GraphSnapshot.new(
        schema_version: "1",
        name: "TS standard",
        metadata: { "collection" => "demo" },
        nodes: [
          NextGraph::Agent::NodeRecord.new(
            id: "sec-1", kind: "section", title: "Scope",
            address: "urn:demo#section:1", canonical: "urn:demo#section:1",
            aliases: [], content_hash: "h1", attributes: { "anchor" => "sec-1" },
          ),
        ],
        relations: [],
      )
      first = NextGraph::LivingStandard.publish(
        snapshot: snapshot, id: "demo-standard", version: "1.0.0",
        signer: signer, trust_policy: policy, registry: registry,
        name: "Demo standard", published_at: "2027-01-01T00:00:00Z",
      )
      second = NextGraph::LivingStandard.update(
        snapshot: snapshot, id: "demo-standard", version: "1.1.0",
        signer: signer, trust_policy: policy, registry: registry,
        published_at: "2027-02-01T00:00:00Z",
      )

      result = node_eval(<<~JS, policy_path, registry.root)
        import { readFileSync } from "node:fs";
        import { join } from "node:path";
        const policy = JSON.parse(readFileSync(process.argv[2], "utf8"));
        const registry = process.argv[3];
        const first = pkg.resolvePackage(registry, "demo-standard", "1.0.0", { trustPolicy: policy });
        const latest = pkg.resolvePackage(registry, "demo-standard", null, { trustPolicy: policy });
        const read = (root, name) => JSON.parse(readFileSync(join(root, name), "utf8"));
        process.stdout.write(JSON.stringify({
          first: {
            version: first.version,
            valid: first.verification.valid,
            signed: first.verification.signed,
            package_id: first.verification.package_id,
            manifest_digest: first.verification.manifest_digest,
            payload_sha256: first.verification.payload_sha256,
            lineage_sha256: first.verification.lineage_sha256,
            publication: read(first.root, "publication.json"),
            changes: read(first.root, "changes.json"),
          },
          latest: {
            version: latest.version,
            manifest_digest: latest.verification.manifest_digest,
            publication: read(latest.root, "publication.json"),
            lineage: read(latest.root, "mxg-lineage.json"),
          },
        }));
      JS

      expect(result["first"]).to include(
        "version" => "1.0.0", "valid" => true, "signed" => true,
        "package_id" => "demo-standard@1.0.0",
        "manifest_digest" => first.manifest_digest,
      )
      expect(result["first"]["publication"]).to include(
        "id" => "demo-standard", "version" => "1.0.0",
        "published_at" => "2027-01-01T00:00:00Z",
        "nodes" => 1, "relations" => 0,
      )
      expect(result["first"]["changes"]).to include(
        "schema_version" => "1", "to_version" => "1.0.0",
      )
      expect(result["first"]["changes"]["events"].size).to eq(1)
      expect(result["first"]["changes"]["events"].first).to include(
        "node_id" => "sec-1", "change_type" => "added", "kind" => "section",
      )
      expect(result["first"]["changes"]["impacts"].first).to include(
        "node_id" => "sec-1", "change_type" => "added",
      )
      expect(result["latest"]).to include(
        "version" => "1.1.0", "manifest_digest" => second.manifest_digest,
      )
      expect(result["latest"]["publication"]).to include(
        "version" => "1.1.0",
        "previous_version" => "1.0.0",
        "previous_manifest_digest" => first.manifest_digest,
      )
      expect(result["latest"]["lineage"].first["package"])
        .to eq("demo-standard@1.1.0")
      expect(result["latest"]["lineage"].first["previous_version"])
        .to eq("1.0.0")
    end
  end

  it "runs the TypeScript package CLI for verification and resolution" do
    Dir.mktmpdir("mxg-ts-cli") do |dir|
      package_dir = build_package(File.join(dir, "package"),
                                  id: "iho", version: "1.0.0")
      policy_path = policy_json(trust_policy, File.join(dir, "policy.json"))
      registry = NextGraph::PackageRegistry.new(File.join(dir, "registry"))
      publish_version(registry, package_dir, id: "iho", version: "1.0.0")

      result, status, stderr = node_cli("verify", package_dir, policy_path)
      expect(stderr).to eq("")
      expect(status).to eq(0)
      expect(result).to include(
        "valid" => true, "signed" => true, "package_id" => "iho@1.0.0",
        "key_id" => "k1",
      )

      integrity, integrity_status, = node_cli("verify", package_dir)
      expect(integrity_status).to eq(0)
      expect(integrity["valid"]).to be(true)

      tampered_dir = File.join(dir, "tampered")
      FileUtils.cp_r(package_dir, tampered_dir)
      File.write(File.join(tampered_dir, "ladl", "iho_label_style.lml"),
                 "tampered\n")
      tampered, tampered_status, = node_cli("verify", tampered_dir, policy_path)
      expect(tampered_status).to eq(1)
      expect(tampered["valid"]).to be(false)
      expect(tampered["diagnostics"].map { |item| item["code"] })
        .to include("mxg:package/entry-digest-mismatch")

      resolved, resolved_status, = node_cli(
        "resolve", registry.root, "iho", "1.0.0", policy_path,
      )
      expect(resolved_status).to eq(0)
      expect(resolved).to include("id" => "iho", "version" => "1.0.0")
      expect(resolved["verification"]).to include(
        "valid" => true, "signed" => true, "key_id" => "k1",
      )

      missing, missing_status, = node_cli("resolve", registry.root, "missing")
      expect(missing_status).to eq(1)
      expect(missing["error"]["code"]).to eq("mxg:registry/not-found")

      invalid, invalid_status, = node_cli("bogus")
      expect(invalid_status).to eq(1)
      expect(invalid["error"]["code"]).to eq("mxg:package/invalid-usage")
    end
  end
end
