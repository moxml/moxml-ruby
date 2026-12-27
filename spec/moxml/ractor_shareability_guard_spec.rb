# frozen_string_literal: true

require "spec_helper"

# Ruby 4.0/4.1 enforce constant shareability when a worker Ractor reads a
# constant (#807: BINDING_FAST_WRAP's Array entries were mutable and a
# worker's XPath over binding nodes aborted). The ractor-safety suite
# covers the paths it walks; this guard walks the constants themselves, so
# the next unshareable constant fails in the main Ractor before a worker
# pool reaches it.
RSpec.describe "Ractor shareability of library constants" do
  # Constants that are intentionally unshareable per-Ractor state belong
  # here with the reason; the guard fails any other unshareable value.
  let(:allowed_unshareable) { {} }

  # Private constants are not listed by Module#constants; collect their
  # names from the source so the guard covers what the library reads from
  # inside its own methods (Entity::TAG_KEY et al).
  def private_constant_names
    Dir.glob(File.expand_path("../../lib/moxml/**/*.rb", __dir__)).flat_map do |path|
      source = File.read(path).gsub("\\\n", "").gsub(/,\s*\n\s*/, ", ")
      source.scan(/^[ \t]*private_constant\s+(.+)$/).flat_map do |(list)|
        list.scan(/:([A-Za-z_][A-Za-z0-9_]*)/).flatten
      end
    end.uniq
  end

  # Every constant value reachable under +root+ that a worker could read
  # as a constant: values of classes and modules under the Moxml namespace,
  # public and private, with classes/modules/methods/procs skipped (they
  # are not shareable values — the runtime handles them itself).
  def unshareable_constants(root, allowed)
    seen = {}
    found = []
    private_names = private_constant_names
    visit = lambda do |mod|
      unless seen[mod]
        seen[mod] = true
        mod_private = private_names.select do |name|
          mod.const_defined?(name, false) && !mod.constants(false).include?(name)
        end
        (mod.constants(false) + mod_private).uniq.each do |name|
          value = begin
            mod.const_get(name, false)
          rescue StandardError, LoadError
            nil
          end
          if value.is_a?(Module)
            visit.call(value) if value.name&.start_with?("Moxml")
          elsif !value.is_a?(Proc) && !value.is_a?(Method)
            key = "#{mod.name}::#{name}"
            if !allowed.key?(key) && !Ractor.shareable?(value)
              found << "#{key} (#{value.class})"
            end
          end
        end
      end
    end
    visit.call(root)
    found
  end

  before do
    skip "Ractor unavailable on this runtime" unless defined?(Ractor)
  end

  it "keeps every constant under Moxml shareable" do
    expect(unshareable_constants(Moxml, allowed_unshareable)).to be_empty
  end

  it "flags an unshareable constant injected into a module" do
    probe = Module.new
    probe.const_set(:MUTABLE, [Object.new])

    expect(unshareable_constants(probe, {})).to include(a_string_matching(/MUTABLE \(Array\)/))
  end
end
