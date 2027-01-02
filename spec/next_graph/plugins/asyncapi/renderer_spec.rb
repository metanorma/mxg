# frozen_string_literal: true

require "spec_helper"
require_relative "spec_support"

RSpec.describe NextGraph::Plugins::Asyncapi::Renderer do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  before do
    skip AsyncapiSpecSupport::SKIP_REASON unless
      AsyncapiSpecSupport::AVAILABLE
  end

  def render_path(path)
    document = NextGraph::Plugins::Asyncapi::Document.load(path)
    described_class.new(document).render
  end

  def render_yaml(yaml)
    document = NextGraph::Plugins::Asyncapi::Document.parse(yaml)
    described_class.new(document).render
  end

  it "renders info, servers, channels and operations for a 3.x document" do
    adoc = render_path(File.join(fixtures, "simple-asyncapi.yml"))
    expect(adoc).to start_with("== Account Service")
    expect(adoc).to include("AsyncAPI version: 3.1.0")
    expect(adoc).to include("== Channels")
    expect(adoc).to include("=== userSignedup")
    expect(adoc).to include("Address: `user/signedup`")
    expect(adoc).to include("== Operations")
    expect(adoc).to include("=== sendUserSignedup")
    expect(adoc).to include("Action: `send`")
    expect(adoc).to include("== Messages")
  end

  it "renders 2.x embedded publish/subscribe as operations" do
    adoc = render_path(File.join(fixtures, "asyncapi-corpus-2x.yaml"))
    expect(adoc).to include("== Operations")
    expect(adoc).to include("=== systems/{systemId}/events publish")
    expect(adoc).to include("=== systems/{systemId}/events subscribe")
  end

  it "converts CommonMark descriptions through ceradoc when available" do
    adoc = render_yaml(<<~YAML)
      asyncapi: 3.1.0
      info:
        title: Described
        description: |
          Common **bold** text.

          See [a link](https://example.com).
    YAML

    expect(adoc).to include("*bold* text.")
    expect(adoc).to include("https://example.com[a link]")
  end

  it "passes descriptions through when the ceradoc markdown hub is absent" do
    stub_const("NextGraph::Plugins::Asyncapi::Renderer::MONOREPO", false)
    adoc = render_yaml(<<~YAML)
      asyncapi: 3.1.0
      info:
        title: Plain
        description: |
          Common **bold** text.

          See [a link](https://example.com).
    YAML

    expect(adoc).to include("Common **bold** text.")
    expect(adoc).to include("See https://example.com[a link].")
  end
end
