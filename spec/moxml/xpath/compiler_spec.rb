# frozen_string_literal: true

require "spec_helper"

RSpec.describe Moxml::XPath::Compiler do
  let(:context) { Moxml.new(:nokogiri) }
  let(:xml) do
    <<~XML
      <root>
        <child id="1">text1</child>
        <child id="2">text2</child>
        <other>other text</other>
      </root>
    XML
  end
  let(:doc) { context.parse(xml) }

  describe ".compile_with_cache" do
    it "compiles a simple path expression" do
      ast = Moxml::XPath::Parser.parse("/root")
      proc = described_class.compile_with_cache(ast)

      expect(proc).to be_a(Proc)
    end

    it "caches compiled expressions" do
      ast = Moxml::XPath::Parser.parse("/root")
      proc1 = described_class.compile_with_cache(ast)
      proc2 = described_class.compile_with_cache(ast)

      expect(proc1).to equal(proc2)
    end

    it "uses different cache keys for different namespaces" do
      ast = Moxml::XPath::Parser.parse("/root")
      proc1 = described_class.compile_with_cache(ast,
                                                 namespaces: { "x" => "http://example.com" })
      proc2 = described_class.compile_with_cache(ast,
                                                 namespaces: { "y" => "http://other.com" })

      expect(proc1).not_to equal(proc2)
    end
  end

  describe "concurrent compilation" do
    # Distinct first-use expressions compiled from worker threads used to
    # abort Prism and corrupt the cache (#788).
    it "compiles distinct expressions from many threads into one cache" do
      described_class::CACHE.clear
      documents = Array.new(4) do |thread_index|
        context.parse(
          "<root>#{(0...15).map { |i| "<item id=\"t#{thread_index}-#{i}\"/>" }.join}</root>",
        )
      end

      threads = documents.each_with_index.map do |document, thread_index|
        Thread.new do
          (0...15).map do |i|
            expression = "/root/item[@id='t#{thread_index}-#{i}']"
            proc = described_class.compile_with_cache(Moxml::XPath::Parser.parse(expression))
            proc.call(document).map(&:name)
          end
        end
      end

      threads.each { |thread| expect(thread.value).to all(eq(["item"])) }
      expect(described_class::CACHE.size).to eq(60)
    end
  end

  describe "Basic compilation" do
    it "compiles and executes /root" do
      ast = Moxml::XPath::Parser.parse("/root")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(1)
      expect(result.first.name).to eq("root")
    end

    it "compiles and executes /root/child" do
      ast = Moxml::XPath::Parser.parse("/root/child")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(2)
      expect(result.map(&:name)).to eq(["child", "child"])
    end

    it "compiles and executes /root/other" do
      ast = Moxml::XPath::Parser.parse("/root/other")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(1)
      expect(result.first.name).to eq("other")
    end
  end

  describe "Axis: child" do
    it "selects direct children" do
      ast = Moxml::XPath::Parser.parse("/root/child")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result.size).to eq(2)
      expect(result.map(&:name)).to all(eq("child"))
    end

    it "returns empty set when no children match" do
      ast = Moxml::XPath::Parser.parse("/root/nonexistent")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_empty
    end
  end

  describe "Axis: self" do
    it "selects the node itself" do
      ast = Moxml::XPath::Parser.parse("/root/self::root")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result.size).to eq(1)
      expect(result.first.name).to eq("root")
    end
  end

  describe "Axis: parent" do
    it "selects parent node" do
      ast = Moxml::XPath::Parser.parse("/root/child/parent::root")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result.size).to eq(2) # Two child elements have same parent
      expect(result.first.name).to eq("root")
    end
  end

  describe "Axis: descendant-or-self (//)" do
    let(:nested_xml) do
      <<~XML
        <root>
          <book price="10">
            <title>Programming Ruby</title>
            <author>Matz</author>
          </book>
          <book price="20">
            <title>Programming Python</title>
            <author>Guido</author>
          </book>
        </root>
      XML
    end
    let(:nested_doc) { context.parse(nested_xml) }

    it "finds all descendants with //" do
      ast = Moxml::XPath::Parser.parse("//title")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(nested_doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(2)
      expect(result.map(&:text)).to contain_exactly("Programming Ruby",
                                                    "Programming Python")
    end

    it "finds nested elements" do
      ast = Moxml::XPath::Parser.parse("//author")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(nested_doc)

      expect(result.size).to eq(2)
      expect(result.map(&:text)).to contain_exactly("Matz", "Guido")
    end

    it "works with wildcards" do
      ast = Moxml::XPath::Parser.parse("//*")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(nested_doc)

      # Should find root, 2 books, 2 titles, 2 authors = 7 elements
      expect(result.size).to be >= 7
    end
  end

  describe "Axis: attribute (@)" do
    let(:attr_xml) do
      <<~XML
        <root>
          <book price="10" isbn="123">
            <title lang="en">Book 1</title>
          </book>
          <book price="20" isbn="456">
            <title lang="fr">Book 2</title>
          </book>
        </root>
      XML
    end
    let(:attr_doc) { context.parse(attr_xml) }

    it "selects attributes with @" do
      ast = Moxml::XPath::Parser.parse("/root/book/@price")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(attr_doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(2)
      expect(result.map(&:value)).to contain_exactly("10", "20")
    end

    it "works with wildcards" do
      ast = Moxml::XPath::Parser.parse("/root/book/@*")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(attr_doc)

      # Each book has 2 attributes (price, isbn) = 4 total
      expect(result.size).to eq(4)
    end

    it "selects nested element attributes" do
      ast = Moxml::XPath::Parser.parse("/root/book/title/@lang")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(attr_doc)

      expect(result.size).to eq(2)
      expect(result.map(&:value)).to contain_exactly("en", "fr")
    end

    it "returns empty when no attributes match" do
      ast = Moxml::XPath::Parser.parse("/root/book/@nonexistent")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(attr_doc)

      expect(result).to be_empty
    end
  end

  describe "Axis: descendant" do
    let(:desc_xml) do
      <<~XML
        <root>
          <parent id="p1">
            <child id="c1">
              <grandchild id="g1">text1</grandchild>
            </child>
            <child id="c2">
              <grandchild id="g2">text2</grandchild>
            </child>
          </parent>
        </root>
      XML
    end
    let(:desc_doc) { context.parse(desc_xml) }

    it "finds all descendants without self" do
      ast = Moxml::XPath::Parser.parse("/root/descendant::grandchild")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(desc_doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(2)
      expect(result.map do |n|
        n.attribute("id")&.value
      end).to contain_exactly("g1", "g2")
    end

    it "does not include the context node itself" do
      ast = Moxml::XPath::Parser.parse("/root/parent/descendant::parent")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(desc_doc)

      # Should not find parent itself, only descendants named parent (none)
      expect(result).to be_empty
    end
  end

  describe "Node tests" do
    it "matches element names" do
      ast = Moxml::XPath::Parser.parse("/root/child")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result.map(&:name)).to all(eq("child"))
    end

    it "handles wildcard" do
      ast = Moxml::XPath::Parser.parse("/root/*")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result.size).to eq(3) # 2 child + 1 other
    end

    it "matches case-insensitively" do
      xml_mixed = "<ROOT><Child>text</Child></ROOT>"
      doc_mixed = context.parse(xml_mixed)

      ast = Moxml::XPath::Parser.parse("/root/child")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc_mixed)

      expect(result.size).to eq(1)
    end
  end

  describe "Literals" do
    it "compiles string literals" do
      ast = Moxml::XPath::AST::Node.string("hello")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to eq("hello")
    end

    it "compiles number literals" do
      ast = Moxml::XPath::AST::Node.number(42)
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to eq(42.0)
    end

    it "compiles float literals" do
      ast = Moxml::XPath::AST::Node.number(3.14)
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to eq(3.14)
    end
  end

  describe "String literals in predicates" do
    # XPath 1.0 §2.4: a literal is everything between its quotes, so a
    # backslash reaches the comparison unchanged — decoding it as an
    # escape made `contains(., 'TOC \o')` test `TOC o` and match nothing.
    let(:field_doc) { context.parse("<a><c>TOC \\o</c><c>plain</c></a>") }

    def select(expression)
      ast = Moxml::XPath::Parser.parse(expression)
      described_class.compile_with_cache(ast).call(field_doc).map(&:text)
    end

    it "compares a single-quoted literal with a backslash" do
      expect(select("//c[contains(., 'TOC \\o')]")).to eq(["TOC \\o"])
    end

    it "compares a double-quoted literal with a backslash" do
      expect(select('//c[contains(., "TOC \\o")]')).to eq(["TOC \\o"])
    end

    it "compares a backslash literal for equality" do
      expect(select("//c[.='TOC \\o']")).to eq(["TOC \\o"])
      expect(select("//c[.='TOC o']")).to be_empty
    end

    it "answers the node itself for a bare string literal" do
      ast = Moxml::XPath::Parser.parse("'TOC \\o'")
      expect(described_class.compile_with_cache(ast).call(field_doc)).to eq("TOC \\o")
    end
  end

  describe "Special nodes" do
    it "handles current node (.)" do
      ast = Moxml::XPath::Parser.parse(".")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to eq(doc)
    end

    it "handles parent node (..)" do
      # Get a child first
      ast = Moxml::XPath::Parser.parse("/root/child")
      proc = described_class.compile_with_cache(ast)
      children = proc.call(doc)

      # Now get parent from child
      parent_ast = Moxml::XPath::Parser.parse("..")
      parent_proc = described_class.compile_with_cache(parent_ast)
      result = parent_proc.call(children.first)

      expect(result.name).to eq("root")
    end
  end

  describe "Complex paths" do
    it "handles multi-step paths" do
      xml_nested = <<~XML
        <root>
          <level1>
            <level2>
              <target>found</target>
            </level2>
          </level1>
        </root>
      XML
      doc_nested = context.parse(xml_nested)

      ast = Moxml::XPath::Parser.parse("/root/level1/level2/target")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc_nested)

      expect(result.size).to eq(1)
      expect(result.first.name).to eq("target")
    end

    it "handles paths that return no results" do
      ast = Moxml::XPath::Parser.parse("/root/nonexistent/child")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_empty
    end
  end

  describe "Nested predicates" do
    # A node-set-valued predicate is existential: the nested path
    # streams its nodes through a block, so evaluating it bare entered
    # on_predicate without one and its `yield matched` raised
    # LocalJumpError. Every predicate strategy evaluates the predicate
    # expression through Compiler#predicate_value.
    let(:w_ns) { "http://schemas.openxmlformats.org/wordprocessingml/2006/main" }
    let(:cells_doc) do
      context.parse(<<~XML)
        <w:document xmlns:w="#{w_ns}">
          <w:tc><w:p/><w:r/></w:tc>
          <w:tc><w:p/></w:tc>
        </w:document>
      XML
    end

    def select_cells(expression)
      ast = Moxml::XPath::Parser.parse(expression)
      proc = described_class.compile_with_cache(ast, namespaces: { "w" => w_ns })
      proc.call(cells_doc).to_a
    end

    it "filters on a nested path whose last node fails a self test" do
      # The last child of the two-children cell is a run, of the other
      # cell a paragraph — only the run cell survives.
      cells = select_cells("//w:tc[*[last()][not(self::w:p)]]")
      expect(cells.size).to eq(1)
      expect(cells.first.children.size).to eq(2)
    end

    it "filters on a nested path whose last node passes a self test" do
      cells = select_cells("//w:tc[*[last()][self::w:r]]")
      expect(cells.size).to eq(1)
      expect(cells.first.children.size).to eq(2)
    end

    it "keeps the not() form working with the self test inside the nested path" do
      cells = select_cells("//w:tc[not(*[last()][self::w:p])]")
      expect(cells.size).to eq(1)
      expect(cells.first.children.size).to eq(2)
    end

    it "filters on a nested position test" do
      expect(select_cells("//w:tc[*[position()=last()]]").size).to eq(2)
      expect(select_cells("//w:tc[*[last()]]").size).to eq(2)
    end

    it "counts the nested path inside a comparison" do
      cells = select_cells("//w:tc[count(*[last()][not(self::w:p)]) = 1]")
      expect(cells.size).to eq(1)
      expect(cells.first.children.size).to eq(2)
    end
  end

  describe "Root node handling" do
    it "selects document root with /" do
      ast = Moxml::XPath::Parser.parse("/")
      proc = described_class.compile_with_cache(ast)
      result = proc.call(doc)

      expect(result).to be_a(Moxml::NodeSet)
      expect(result.size).to eq(1)
      # Root should be the document or root element
    end
  end

  describe "Error handling" do
    it "handles malformed AST gracefully" do
      # Create an AST with an unknown type
      ast = Moxml::XPath::AST::Node.new(:unknown_type)

      expect do
        described_class.compile_with_cache(ast)
      end.to raise_error(NoMethodError, /on_unknown_type/)
    end

    it "raises a named error for a function the engine does not implement" do
      ast = Moxml::XPath::Parser.parse("empty(/root)")

      expect do
        described_class.compile_with_cache(ast)
      end.to raise_error(Moxml::XPath::Error, /function empty is not supported/)
    end
  end

  describe "Cache behavior" do
    it "limits cache size" do
      # Generate many different expressions
      cache = Moxml::XPath::Cache.new(5)
      compiler_class = Class.new(described_class) do
        const_set(:CACHE, cache)
      end

      10.times do |i|
        ast = Moxml::XPath::Parser.parse("/root/child#{i}")
        compiler_class.compile_with_cache(ast)
      end

      expect(cache.size).to be <= 5
    end
  end
end
