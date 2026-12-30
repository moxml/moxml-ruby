# frozen_string_literal: true

require "spec_helper"

# Nodes created from an HTML-parsed document are minted through the same
# wrapper classes as XML parses; without that registration the created
# nodes are bare binding natives and the mutation contract (text=, the
# wrapper caches) answers NoMethodError instead of updating the tree.
RSpec.describe "mutation of parsed HTML documents" do
  let(:context) { Moxml.new(:leptris) }

  it "mints contract wrappers for elements created on an HTML document" do
    doc = context.parse_html(
      "<html><body><main><p>x</p></main></body></html>",
    )
    root = doc.at_css("main")
    tag = doc.create_element("div")
    tag["class"] = "solo"
    tag.text = "Hello"
    root.add_child(tag)
    doc.at_css("p").text = "y"

    expect(doc.to_html).to include('<div class="solo">Hello</div>')
    expect(doc.at_css("p").text).to eq("y")
  end
end
