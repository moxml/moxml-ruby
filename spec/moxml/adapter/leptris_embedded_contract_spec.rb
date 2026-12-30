# frozen_string_literal: true

require "spec_helper"

# leptris-ruby#808: the cold-walk contract state (native self, context,
# adapter, parent link, document stamp, children memo + generation) lives
# in the native struct's contract slots for the Identity wrapper classes,
# the hot `children`/`text` faces serve the walk in C, and the C NodeSet
# `each` serves the prewrapped adopted path directly. These specs pin the
# observable contract: slot-primed wrappers carry no instance-variable
# table, memos retire on mutation, entity-bearing documents take the
# Ruby entity path, and the cold walk stays inside its allocation gate.
RSpec.describe "leptris embedded wrapper contract (leptris-ruby#808)" do
  before do
    skip "leptris adapter unavailable" unless Moxml::Adapter.available?(:leptris)
    unless Moxml::Adapter::Leptris::NATIVE_READ_LAYER &&
        defined?(Leptris::XML::Native) &&
        Leptris::XML::Native.respond_to?(:define_hot_children) &&
        Leptris::XML::NativeNode.method_defined?(:contract_prime)
      skip "binding lacks the embedded contract slots"
    end
  end

  let(:ctx) { Moxml.new(:leptris) }

  let(:xml) do
    parts = ["<catalog>"]
    8.times do |i|
      parts << %(<record id="r#{i}"><field>v#{i}a</field><field>v#{i}b</field></record>)
    end
    parts << "</catalog>"
    parts.join
  end

  let(:doc) { ctx.parse(xml) }

  def walk_elements(node, acc = [])
    node.children.each do |child|
      if child.is_a?(Moxml::Element)
        acc << child
        walk_elements(child, acc)
      end
    end
    acc
  end

  it "primes walk wrappers through native slots, not instance variables" do
    elements = walk_elements(doc.root)
    expect(elements.size).to eq(24)

    elements.each do |el|
      expect(el.primed?).to be(true)
      expect(el.native).to equal(el)
      expect(el.context).to equal(ctx)
      expect(el.adapter).to equal(Moxml::Adapter::Leptris)
      expect(el.parent_node).to be_a(Moxml::Node)
    end

    ivars = %i[@native @context @adapter @children @children_gen]
    elements.each do |el|
      expect(ivars.select { |iv| el.instance_variable_defined?(iv) }).to eq([])
      expect(el.instance_variables).to be_empty
    end
  end

  it "reads name, text and kind through the primed slots" do
    leaf = walk_elements(doc.root).find { |el| el.name == "field" }
    expect([leaf.element?, leaf.text?, leaf.parent_node.name,
            leaf.text, leaf.element?, leaf.instance_variables])
      .to eq([true, false, "record", "v0a", true, []])

    text_node = leaf.children.first
    expect([text_node.text?, text_node.text,
            text_node.parent_node.equal?(leaf),
            text_node.children.to_a, text_node.instance_variables])
      .to eq([true, "v0a", true, [], []])
  end

  it "memoizes children in the native slot and retires on mutation" do
    root = doc.root
    first = root.children
    expect(first).to be_a(Moxml::NodeSet)
    expect(root.children).to equal(first)
    expect(first.map(&:name)).to eq(%w[record] * 8)

    names = []
    returned = first.each { |c| names << c.name }
    expect(returned).to equal(first)
    expect(names).to eq(%w[record] * 8)

    expect(first.each.to_a.map(&:name)).to eq(%w[record] * 8)
    broken = first.each { |c| break c.name if c.name }
    expect(broken).to eq("record")

    root.add_child(doc.create_element("extra"))
    second = root.children
    expect(second).not_to equal(first)
    expect(second.map(&:name)).to eq((%w[record] * 8) + ["extra"])

    root.children.first.remove
    third = root.children
    expect(third.map(&:name)).to eq((%w[record] * 7) + ["extra"])
  end

  it "takes the Ruby entity path on marker-bearing documents" do
    ent = ctx.parse("<r><a>x&nbsp;y</a></r>")
    a = ent.root.children.first
    kids = a.children
    expect(kids.map { |c| c.class.name.to_s }).to include("Moxml::Wrappers::EntityReference")
    expect(kids.map(&:text)).to eq(["x", "", "y"])
    expect(a.text).to eq("x&nbsp;y")
    expect(a.children).to equal(kids)
    expect(ent.root.text).to eq("x&nbsp;y")
  end

  it "answers the document-state stamp contract the C hot children face reads" do
    clean = doc.root
    stamp = clean.doc_state_stamp
    expect(stamp).to be_an(Integer)
    expect(stamp & 3).to eq(0)
    expect(clean.children.map(&:name)).to eq(%w[record] * 8)

    ent = ctx.parse("<r><a>x&nbsp;y</a></r>")
    expect(ent.root.doc_state_stamp & 3).not_to eq(0)
  end

  it "keeps the cold walk+read inside the allocation gate" do
    gate_xml = begin
      parts = ["<catalog>"]
      100.times do |i|
        parts << %(<record id="r#{i}"><field>v#{i}</field><field>b</field><field>c</field><field>d</field></record>)
      end
      parts << "</catalog>"
      parts.join
    end
    walk = lambda do |node|
      node.children.each do |child|
        if child.is_a?(Moxml::Element)
          child.name
          child.text
          walk.call(child)
        end
      end
    end

    # warm the classes/probes, then measure one cold parse + walk
    walk.call(ctx.parse(gate_xml).root)
    GC.start
    before = GC.stat(:total_allocated_objects)
    walk.call(ctx.parse(gate_xml).root)
    allocated = GC.stat(:total_allocated_objects) - before

    # 901 wrappers + 501 child arrays + 501 NodeSets + ~500 text
    # strings + parse/root overhead = 2,431 measured on macOS/Linux.
    # Windows measures ~4,240 for the same walk (Ruby 3.3 and 4.1);
    # a regression to per-wrapper Ruby ivar tables adds ~1,800 hidden
    # field objects on every platform, so keep that headroom above the
    # platform baseline.
    limit = Gem.win_platform? ? 5_000 : 3_000
    expect(allocated).to be < limit
  end
end
