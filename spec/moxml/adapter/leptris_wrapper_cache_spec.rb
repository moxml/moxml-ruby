# frozen_string_literal: true

require "spec_helper"

# Destructive writes (replace_children, set_text_content) release the
# replaced nodes' memory, which the engine can reuse for new nodes. The
# binding memoizes one wrapper per C node address (Document#wrapper_cache)
# and the native layer keeps a second address-keyed cache
# (Document#native_cache); a wrap at a reused address would otherwise
# return the old node's wrapper and cached content. The adapter clears
# both caches after those writes.
RSpec.describe "Leptris wrapper cache invalidation" do
  let(:ctx) { Moxml.new(:leptris) }

  before do
    skip "leptris not installed" unless Moxml::Adapter.available?(:leptris)
  end

  # Simulate the engine reusing a released node's address for a newly
  # created node: seed the cache slots at the new address with the old
  # node's wrappers. Without invalidation the subsequent wrap returns
  # those stale wrappers.
  def seed_stale_wrappers(bdoc, stale, fresh)
    bdoc.wrapper_cache[fresh.c_address] = stale
    return unless defined?(Leptris::XML::NativeNode)

    bdoc.native_cache[fresh.c_address] =
      Leptris::XML::NativeNode.from(bdoc, stale.c_ptr)
  end

  it "clears the binding and native wrapper caches on replace_children" do
    doc = ctx.parse("<r><p><a>old</a></p></r>")
    pnode = doc.at("//p")
    bdoc = pnode.native.document
    fresh = bdoc.create_element("b")
    seed_stale_wrappers(bdoc, pnode.native.children.first, fresh)

    pnode.inner_xml = "<c/>"

    expect(Leptris::XML::Node.wrap(fresh.c_ptr, bdoc).name).to eq("b")
    return unless defined?(Leptris::XML::NativeNode)

    expect(Leptris::XML::NativeNode.from(bdoc, fresh.c_ptr).name).to eq("b")
  end

  it "clears the binding and native wrapper caches on set_text_content" do
    doc = ctx.parse("<r><p><a>old</a></p></r>")
    pnode = doc.at("//p")
    bdoc = pnode.native.document
    fresh = bdoc.create_element("d")
    seed_stale_wrappers(bdoc, pnode.native.children.first, fresh)

    pnode.content = "x"

    expect(Leptris::XML::Node.wrap(fresh.c_ptr, bdoc).name).to eq("d")
    return unless defined?(Leptris::XML::NativeNode)

    expect(Leptris::XML::NativeNode.from(bdoc, fresh.c_ptr).name).to eq("d")
  end
end
