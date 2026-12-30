# frozen_string_literal: true

require "spec_helper"

# WHATWG input preparation on the HTML parse lanes (issue #915):
# newline normalisation, U+0000 handling per insertion context,
# text-node coalescing, and the scripting flag's noscript raw-text
# semantics.
RSpec.describe "HTML input preparation" do
  let(:ctx) { Moxml.new(:leptris) }

  describe "newline normalisation" do
    it "normalises CRLF and lone CR in text" do
      doc = ctx.parse_html("<p>a\r\nb\rc</p>")
      expect(doc.at_xpath("//p").text).to eq("a\nb\nc")
    end

    it "normalises before pre's leading-newline strip" do
      expect(ctx.parse_html("<pre>\r\nA</pre>").at_xpath("//pre").text).to eq("A")
      expect(ctx.parse_html("<pre>\rA</pre>").at_xpath("//pre").text).to eq("A")
    end

    it "normalises a fragment source" do
      frag = ctx.parse_html_fragment("<p>a\r\nb</p>")
      expect(frag.children.first.text).to eq("a\nb")
    end
  end

  describe "U+0000 handling" do
    it "ignores NUL in HTML content" do
      doc = ctx.parse_html("<p>a\u0000b</p>")
      expect(doc.at_xpath("//p").text).to eq("ab")
    end

    it "leaves no empty text node behind when NUL is the only content" do
      doc = ctx.parse_html("<body>\u0000")
      body = doc.root.children.find { |c| c.element? && c.name == "body" }
      expect(body.children).to be_empty
    end

    it "keeps the frameset for a NUL-only body run" do
      doc = ctx.parse_html("<html>\u0000<frameset></frameset>")
      expect(doc.root.children.map(&:name)).to include("frameset")
      expect(doc.at_xpath("//body")).to be_nil
    end

    it "replaces NUL with U+FFFD in foreign content" do
      svg = ctx.parse_html("<svg>a\u0000b</svg>")
        .at_xpath("//*[local-name()='svg']")
      expect(svg.text).to eq("a\uFFFDb")

      mrow = ctx.parse_html("<math><mrow>a\u0000b</mrow></math>")
        .at_xpath("//*[local-name()='mrow']")
      expect(mrow.text).to eq("a\uFFFDb")
    end

    it "drops NUL at foreign integration points (HTML insertion rules)" do
      mi = ctx.parse_html("<math><mi>a\u0000b</mi></math>")
        .at_xpath("//*[local-name()='mi']")
      expect(mi.text).to eq("ab")

      foreign = ctx.parse_html(
        "<svg><foreignObject>a\u0000b</foreignObject></svg>",
      ).at_xpath("//*[local-name()='foreignObject']")
      expect(foreign.text).to eq("ab")
    end

    it "replaces NUL with U+FFFD in raw-text and RCDATA elements" do
      expect(ctx.parse_html("<script>a\u0000b</script>").at_xpath("//script").text)
        .to eq("a\uFFFDb")
      expect(ctx.parse_html("<style>a\u0000b</style>").at_xpath("//style").text)
        .to eq("a\uFFFDb")
      expect(ctx.parse_html("<textarea>a\u0000b</textarea>")
        .at_xpath("//textarea").text).to eq("a\uFFFDb")
      expect(ctx.parse_html("<plaintext>a\u0000b")
        .at_xpath("//plaintext").text).to eq("a\uFFFDb")
    end

    it "replaces NUL with U+FFFD in foreign CDATA" do
      svg = ctx.parse_html("<svg><![CDATA[a\u0000b]]></svg>")
        .at_xpath("//*[local-name()='svg']")
      expect(svg.text).to eq("a\uFFFDb")
    end

    it "replaces NUL with U+FFFD in comments and attribute values" do
      doc = ctx.parse_html(%(<body><!--a\u0000b--><p title="a\u0000b">x</p>))
      body = doc.at_xpath("//body")
      comment = body.children.find { |c| c.node_type == :comment }
      expect(comment.text).to eq("a\uFFFDb")
      expect(doc.at_xpath("//p")["title"]).to eq("a\uFFFDb")
    end

    it "applies the same NUL rules to fragments" do
      frag = ctx.parse_html_fragment("<p>a\u0000b</p>")
      expect(frag.children.first.text).to eq("ab")

      svg = ctx.parse_html_fragment("a\u0000b", context_tag: "svg svg")
      expect(svg.children.first.text).to eq("a\uFFFDb")
    end
  end

  describe "text-node coalescing" do
    it "merges character data split by a bogus end tag" do
      p = ctx.parse_html("<p>a</x> b</p>").at_xpath("//p")
      expect(p.children.size).to eq(1)
      expect(p.text).to eq("a b")
    end

    it "merges text following a nested block" do
      div = ctx.parse_html("<div>x<div></div>x</span>x</div>").at_xpath("//div")
      expect(div.children.map(&:node_type)).to eq(%i[text element text])
      expect(div.children.last.text).to eq("xx")
    end

    it "merges formatting-element reconstruction text" do
      b = ctx.parse_html("<b>Test</i>Test").at_xpath("//b")
      expect(b.children.size).to eq(1)
      expect(b.text).to eq("TestTest")
    end
  end

  describe "scripting flag" do
    it "parses noscript content as raw text when scripting: true" do
      doc = ctx.parse_html(
        %(<p id="s"><noscript><strong>A</strong></noscript><span>B</span></p>),
        scripting: true,
      )
      p = doc.at_xpath("//p")
      expect(p.children.map(&:name)).to eq(%w[noscript span])
      expect(p.children.first.text).to eq("<strong>A</strong>")
    end

    it "keeps HTML parsing of noscript content when scripting is false" do
      doc = ctx.parse_html(
        %(<p id="s"><noscript><strong>A</strong></noscript><span>B</span></p>),
      )
      noscript = doc.at_xpath("//noscript")
      expect(noscript.children.map(&:name)).to eq(["strong"])
    end

    it "does not rewrite noscript text inside raw-text, comments, or attributes" do
      doc = ctx.parse_html(
        %(<script>var s = "<noscript>x</noscript>";</script>) +
        %(<!-- <noscript> --><p title="<noscript>">t</p>),
        scripting: true,
      )
      expect(doc.at_xpath("//script").text)
        .to eq(%(var s = "<noscript>x</noscript>";))
      head = doc.root.children.find { |c| c.element? && c.name == "head" }
      comment = head.children.find { |c| c.node_type == :comment }
      expect(comment.text).to eq(" <noscript> ")
      expect(doc.at_xpath("//p")["title"]).to eq("<noscript>")
      expect(doc.at_xpath("//noframes")).to be_nil
      expect(doc.at_xpath("//*[local-name()='noframes']")).to be_nil
    end

    it "handles the comment terminator inside noscript raw text" do
      doc = ctx.parse_html("<noscript><!--</noscript>--></noscript>",
                           scripting: true)
      expect(doc.at_xpath("//noscript").text).to eq("<!--")
      body = doc.root.children.find { |c| c.element? && c.name == "body" }
      expect(body.text).to eq("-->")
    end

    it "parses noscript as raw text in fragments with scripting: true" do
      frag = ctx.parse_html_fragment(
        "<noscript><strong>A</strong></noscript>", scripting: true
      )
      expect(frag.children.map(&:name)).to eq(["noscript"])
      expect(frag.children.first.text).to eq("<strong>A</strong>")
    end
  end

  describe "nokogiri adapter" do
    let(:ctx) { Moxml.new(:nokogiri) }

    it "raises on scripting: true for the libxml2 HTML4 lane" do
      expect { ctx.parse_html("<p>x</p>", scripting: true) }
        .to raise_error(Moxml::AdapterError, /scripting flag/)
    end
  end
end
