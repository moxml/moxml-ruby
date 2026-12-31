# frozen_string_literal: true

require "spec_helper"

# The gemspec declares rexml (#669): the XSD layer reads schema units
# with REXML through lazy requires (moxml#522), so nothing at load time
# reveals the dependency — and Ruby 4 no longer bundles rexml. Under
# Bundler a lazy require of a gem the bundle does not declare raises
# LoadError even when it is installed system-wide; a consumer that
# declared only moxml and its engine hit it on the first validation
# that reported findings.
RSpec.describe "moxml.gemspec" do
  it "declares rexml as a runtime dependency" do
    specification = Gem::Specification.load(File.expand_path("../../moxml.gemspec", __dir__))

    expect(specification.runtime_dependencies.map(&:name)).to include("rexml")
  end

  # The YAML/JSON format faces (moxml#941) load yeptris lazily, so
  # nothing at load time reveals the dependency — under Bundler an
  # undeclared lazy require raises LoadError even when the gem is
  # installed system-wide. teptris (the TOML face engine) is optional:
  # it has no JRuby or Windows mswin native extension, so a hard
  # dependency would break `gem install moxml` on those platforms.
  it "declares yeptris as a runtime dependency and leaves teptris optional" do
    specification = Gem::Specification.load(File.expand_path("../../moxml.gemspec", __dir__))
    names = specification.runtime_dependencies.map(&:name)

    expect(names).to include("yeptris")
    expect(names).not_to include("teptris")
  end
end
