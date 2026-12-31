# frozen_string_literal: true

# Task-based Nokogiri -> moxml migration example (moxml-ruby#967).
# Run: ruby -Ilib examples/migration/nokogiri_to_moxml.rb
require "moxml"

XML = <<~XML
  <?xml version="1.0" encoding="UTF-8"?>
  <catalog>
    <item id="1"><name>Alpha</name></item>
    <item id="2"><name>Beta</name></item>
  </catalog>
XML

ctx = Moxml.new(:leptris)
doc = ctx.parse(XML, policy: :untrusted)
root = doc.root

# Query: XPath + CSS (same selectors as Nokogiri's common surface)
ids = doc.xpath("//item/@id").map(&:value)
names = root.css("item > name").map(&:text)
raise "xpath mismatch: #{ids.inspect}" unless ids == %w[1 2]
raise "css mismatch: #{names.inspect}" unless names == %w[Alpha Beta]

# Build: builder API instead of Nokogiri::XML::Builder
builder = Moxml::Builder.new(ctx)
builder.build do |xml|
  xml.declaration version: "1.0", encoding: "UTF-8"
  xml.library do
    xml.book(id: "1") do
      xml.title("Ruby Programming")
    end
  end
end
built = builder.doc
raise "builder mismatch" unless built.xpath("//book/@id").map(&:value) == ["1"]

# Mutate: same document wrappers, adapter-neutral
extra = doc.create_element("item")
extra["id"] = "3"
extra_name = doc.create_element("name")
extra_name.text = "Gamma"
extra.add_child(extra_name)
root.add_child(extra)
raise "mutation mismatch" unless doc.xpath("//item/@id").map(&:value) == %w[1 2 3]

# Validate: XSD (and RELAX NG) through the context
XSD = <<~XSD
  <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
    <xs:element name="catalog">
      <xs:complexType>
        <xs:sequence>
          <xs:element name="item" minOccurs="1" maxOccurs="unbounded">
            <xs:complexType>
              <xs:sequence>
                <xs:element name="name" type="xs:string"/>
              </xs:sequence>
              <xs:attribute name="id" type="xs:integer" use="required"/>
            </xs:complexType>
          </xs:element>
        </xs:sequence>
      </xs:complexType>
    </xs:element>
  </xs:schema>
XSD
schema = ctx.xsd(XSD)
raise "valid doc rejected" unless schema.valid?(doc)

invalid = ctx.parse("<catalog><item/></catalog>", policy: :untrusted)
raise "invalid doc accepted" if schema.valid?(invalid)

# Transform: XSLT through the same context
XSLT = <<~XSLT
  <xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">
    <xsl:template match="/">
      <count><xsl:value-of select="count(/catalog/item)"/></count>
    </xsl:template>
  </xsl:stylesheet>
XSLT
out = ctx.xslt(XSLT).apply_to_string(doc)
raise "xslt mismatch: #{out.inspect}" unless out.include?("<count>3</count>")

# Canonicalize + digest without re-parsing through another library
canonical = Moxml::C14n.canonicalize(doc)
digest = Moxml::Streaming.digest(doc.to_xml(indent: 0))
raise "c14n mismatch" unless canonical.start_with?("<catalog>")
raise "digest mismatch" unless digest.match?(/\A[0-9a-f]{64}\z/)

# HTML and serialization differences: moxml emits long-form empty elements.
html = ctx.parse_html("<p>Hi")
raise "html mismatch" unless html.to_html.include?("<p>Hi</p>")

empty = ctx.parse('<r a="1"/>', policy: :untrusted).to_xml(indent: 0).strip
raise "serialization mismatch: #{empty.inspect}" unless empty == '<r a="1"></r>'

# Security: the untrusted profile rejects DOCTYPE and never resolves
# external entities (Nokogiri requires explicit options for this).
begin
  Moxml.parse('<!DOCTYPE x [<!ENTITY a "b">]><x>&a;</x>', policy: :untrusted)
  raise "DOCTYPE was not rejected"
rescue Moxml::DoctypeForbiddenError
  nil
end

puts "ok"
