# frozen_string_literal: true

require "spec_helper"

# Context#parse_html_fragment (#353): WHATWG fragment semantics on
# the moxml surface — head-swept elements stay at fragment top
# level, table-structure tags follow the in-body rules, whitespace
# is preserved. The leptris lane composes over the binding's
# fragment face (leptris-ruby#422); nokogiri maps to
# Nokogiri::HTML5.fragment.
RSpec.describe "Context#parse_html_fragment" do
  describe "nokogiri" do
    let(:ctx) { Moxml.new(:nokogiri) }

    it "keeps head-swept elements at fragment top level" do
      frag = ctx.parse_html_fragment("<title>T</title><p>x</p>")
      expect(frag.children.map(&:name)).to eq(%w[title p])
      expect(frag.children.first).to be_element
    end

    it "drops table-structure elements, keeping their text" do
      frag = ctx.parse_html_fragment("<td>cell</td>")
      expect(frag.children.map(&:name)).to eq(["text"])
      expect(frag.children.first.text).to eq("cell")
    end

    it "preserves whitespace-only text" do
      frag = ctx.parse_html_fragment("  <p>lead ws</p>  ")
      expect(frag.children.map(&:name).first).to eq("text")
    end

    it "is enumerable and serializes as children joined" do
      frag = ctx.parse_html_fragment("<p>a</p>tail")
      expect(frag.size).to eq(2)
      expect(frag.to_html).to eq("<p>a</p>tail")
      expect(frag).not_to be_empty
      expect(ctx.parse_html_fragment("")).to be_empty
    end

    it "wraps children with the context" do
      frag = ctx.parse_html_fragment("<p>x</p>")
      expect(frag.children.first.context).to eq(ctx)
    end

    it "parses explicit HTML contexts through Nokogiri's context element" do
      frag = ctx.parse_html_fragment("<td>cell</td>", context_tag: :tr)
      expect(frag.children.map(&:name)).to eq(["td"])
      expect(frag.children.first.text).to eq("cell")
    end

    it "parses foreign svg/math contexts" do
      svg = ctx.parse_html_fragment("<g></g>", context_tag: "svg svg")
      expect(svg.children.first.name).to eq("g")
      expect(svg.children.first.namespace_uri)
        .to eq(Moxml::HtmlFragmentContext::SVG_NAMESPACE)

      desc = ctx.parse_html_fragment("<div>x</div>", context_tag: "svg desc")
      expect(desc.children.first.name).to eq("div")
      expect(desc.children.first.namespace_uri).to be_nil
    end

    it "parses noscript as raw text with scripting: true" do
      frag = ctx.parse_html_fragment(
        "<noscript><strong>A</strong></noscript>", scripting: true
      )
      expect(frag.children.map(&:name)).to eq(["noscript"])
      expect(frag.children.first.text).to eq("<strong>A</strong>")
    end
  end

  describe "leptris" do
    let(:ctx) { Moxml.new(:leptris) }

    before do
      unless Moxml::Adapter::Leptris::HTML_FRAGMENT
        skip "binding #{Leptris::VERSION} predates the #353 fragment face"
      end
    end

    it "keeps head-swept elements at fragment top level" do
      frag = ctx.parse_html_fragment("<title>T</title><p>x</p>")
      expect(frag.children.map(&:name)).to eq(%w[title p])
    end

    it "parses inside a table context" do
      frag = ctx.parse_html_fragment("<b>x</b>", context_tag: :td)
      expect(frag.children.map(&:name)).to eq(%w[b])
    end

    it "accepts any HTML tag as a context" do
      frag = ctx.parse_html_fragment("<p>x</p>", context_tag: :nope)
      expect(frag.children.map(&:name)).to eq(["p"])
    end

    it "parses foreign svg and math contexts" do
      svg = ctx.parse_html_fragment("<g></g>", context_tag: "svg svg")
      expect(svg.children.first.name).to eq("g")
      expect(svg.children.first.namespace_uri)
        .to eq(Moxml::HtmlFragmentContext::SVG_NAMESPACE)

      desc = ctx.parse_html_fragment("<div>x</div>", context_tag: "svg desc")
      expect(desc.children.first.name).to eq("div")
      expect(desc.children.first.namespace_uri).to be_nil

      mtext = ctx.parse_html_fragment("<b>x</b>", context_tag: "math mtext")
      expect(mtext.children.first.name).to eq("b")
      expect(mtext.children.first.namespace_uri).to be_nil
    end

    it "lifts foreign-content breakout elements to the fragment top level" do
      frag = ctx.parse_html_fragment("<p>x", context_tag: "svg svg")
      expect(frag.children.map(&:name)).to eq(["p"])
      expect(frag.children.first.namespace_uri).to be_nil
    end

    it "handles table and row contexts" do
      table = ctx.parse_html_fragment("<a><tr>", context_tag: :table)
      expect(table.children.map(&:name)).to eq(%w[a tbody])

      row = ctx.parse_html_fragment("</tr><td>", context_tag: :tr)
      expect(row.children.map(&:name)).to eq(["td"])
    end

    it "handles WPT 2027 fragment-context edge cases" do # rubocop:disable RSpec/MultipleExpectations
      svg_path = ctx.parse_html_fragment("<g></path>X", context_tag: "svg path")
      expect(svg_path.children.map(&:name)).to eq(["g"])
      expect(svg_path.children.first.children.map(&:text).join).to eq("X")

      table = ctx.parse_html_fragment("<table><tr>", context_tag: :table)
      expect(table.children.map(&:name)).to eq(["tbody"])
      expect(table.children.first.children.map(&:name)).to eq(["tr"])

      tbody = ctx.parse_html_fragment("<a><tr>", context_tag: :tbody)
      expect(tbody.children.map(&:name)).to eq(%w[a tr])

      colgroup = ctx.parse_html_fragment("<a><col>", context_tag: :colgroup)
      expect(colgroup.children.map(&:name)).to eq(["col"])

      select = ctx.parse_html_fragment("<input><option>", context_tag: :select)
      expect(select.children.map(&:name)).to eq(["option"])

      script = ctx.parse_html_fragment("<!-- inside </script> -->", context_tag: :script)
      expect(script.children.map(&:text).join).to eq("<!-- inside </script> -->")

      breakout = ctx.parse_html_fragment("<p></p><foo>", context_tag: "svg svg")
      expect(breakout.children.map(&:name)).to eq(%w[p foo])
      expect(breakout.children.last.namespace_uri)
        .to eq(Moxml::HtmlFragmentContext::SVG_NAMESPACE)

      frame = ctx.parse_html_fragment("</frameset><frame>", context_tag: :frameset)
      expect(frame.children.map(&:name)).to eq(["frame"])

      template = ctx.parse_html_fragment("<form><div>E</form>F", context_tag: :template)
      expect(template.children.map(&:name)).to eq(%w[form text])
      expect(template.children.first.children.map(&:name)).to eq(["div"])
      expect(template.children.first.children.first.text).to eq("E")
      expect(template.children.last.text).to eq("F")
    end

    it "parses noscript as raw text with scripting: true" do
      frag = ctx.parse_html_fragment(
        "<noscript><strong>A</strong></noscript><span>B</span>",
        scripting: true,
      )
      expect(frag.children.map(&:name)).to eq(%w[noscript span])
      expect(frag.children.first.text).to eq("<strong>A</strong>")
    end

    it "raises a named error for an unknown context namespace" do
      expect { ctx.parse_html_fragment("<p/>", context_tag: "xhtml div") }
        .to raise_error(Moxml::AdapterError, /unknown HTML fragment context namespace/)
    end

    it "raises a named error for a malformed context" do
      expect { ctx.parse_html_fragment("<p/>", context_tag: "svg 1bad") }
        .to raise_error(Moxml::AdapterError, /invalid HTML fragment context/)
    end

    it "drops table-structure elements, keeping their text" do
      frag = ctx.parse_html_fragment("<td>cell</td>")
      expect(frag.children.map(&:name)).to eq(["text"])
      expect(frag.children.first.text).to eq("cell")
    end

    it "serializes as children joined" do
      expect(ctx.parse_html_fragment("<p>a</p>tail").to_html).to eq("<p>a</p>tail")
    end
  end

  describe "adapters without fragment support" do
    it "raise a named AdapterError" do
      expect { Moxml.new(:rexml).parse_html_fragment("<p>x</p>") }
        .to raise_error(Moxml::AdapterError, /HTML fragment parsing/)
    end
  end
end
