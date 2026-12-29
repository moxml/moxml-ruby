# frozen_string_literal: true

require "spec_helper"

# Processing model §Security: the untrusted-document profile (normative):
# pinned here. Every adapter answers the attack corpus identically: the
# same typed refusal with the same stable reason code, or the same bounded
# document. The default (no-policy) parse of benign DOCTYPE documents is
# unchanged.
RSpec.describe "untrusted-document profile consistency" do
  let(:adapters) { AttackCorpus.adapters }

  def snapshot_of(doc)
    AttackCorpus.snapshot(doc)
  end

  def check_expectations(snapshot, expected)
    return unless expected

    expect(snapshot[:root_name]).to eq(expected["root_name"]) if expected.key?("root_name")
    if expected.key?("element_count")
      expect(snapshot[:element_count]).to eq(expected["element_count"])
    end
    if expected.key?("attribute_count")
      expect(snapshot[:attribute_count]).to eq(expected["attribute_count"])
    end
    expect(snapshot[:text_length]).to eq(expected["text_length"]) if expected.key?("text_length")
  end

  def outcome_for(adapter, test_case)
    context = Moxml.new(adapter)
    input = AttackCorpus.input_for(test_case)
    options = AttackCorpus.policy_options(test_case)
    doc = context.parse(input, options)
    {
      decision: :allow,
      snapshot: snapshot_of(doc),
      error_class: nil,
      reason: nil,
    }
  rescue Moxml::ParsePolicyError => e
    {
      decision: :reject,
      snapshot: nil,
      error_class: e.class.name,
      reason: e.reason.to_s,
    }
  rescue StandardError => e
    {
      decision: :error,
      snapshot: nil,
      error_class: e.class.name,
      reason: e.message.lines.first.to_s.strip,
    }
  end

  it "has at least two adapters available to compare" do
    expect(adapters.size).to be >= 2
  end

  AttackCorpus.cases.each do |test_case|
    it "answers #{test_case['id']} identically across adapters" do
      outcomes = adapters.to_h { |name| [name, outcome_for(name, test_case)] }

      outcomes.each do |name, outcome|
        if test_case["decision"] == "reject"
          expect(outcome[:decision]).to eq(:reject),
                                        "#{name}: #{outcome.inspect}"
          expect(outcome[:reason]).to eq(test_case["reason"]), name.to_s
          expect(outcome[:error_class])
            .to eq(AttackCorpus.error_class_for(test_case["reason"]).name), name.to_s
        else
          expect(outcome[:decision]).to eq(:allow),
                                        "#{name}: #{outcome.inspect}"
          check_expectations(outcome[:snapshot], test_case["expect"])
        end
      end

      comparable = outcomes.transform_values do |outcome|
        outcome.slice(:decision, :snapshot, :error_class, :reason)
      end
      expect(comparable.values.uniq.size)
        .to eq(1), "adapters diverged on #{test_case['id']}: #{comparable.inspect}"
    end
  end

  it "keeps the default parse of benign DOCTYPE documents unchanged" do
    xml = '<!DOCTYPE r [<!ENTITY x "v">]><r>&x;</r>'
    outcomes = adapters.to_h do |name|
      doc = Moxml.new(name).parse(xml)
      [
        name,
        {
          root: doc.root.name,
          text: doc.root.text,
          doctype: doc.to_xml(indent: 0).include?("<!ENTITY x"),
          reference: doc.to_xml(indent: 0).include?("&x;"),
        },
      ]
    end
    expect(outcomes.values.uniq.size).to eq(1)
    expect(outcomes.values.first).to include(
      root: "r", text: "&x;", doctype: true, reference: true,
    )
  end

  it "rejects malformed input under the profile on every adapter" do
    adapters.each do |name|
      expect { Moxml.new(name).parse("<r>", policy: :untrusted) }
        .to raise_error(Moxml::ParseError)
    end
  end
end
