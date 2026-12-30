# frozen_string_literal: true

module XSLT2SpecHelpers
  XSLT_NAMESPACE = "http://www.w3.org/1999/XSL/Transform"

  def stylesheet(body, version: "2.0", extra_ns: "")
    <<~XSL
      <xsl:stylesheet xmlns:xsl="#{XSLT_NAMESPACE}"#{extra_ns} version="#{version}">
      #{body}
      </xsl:stylesheet>
    XSL
  end

  def compile_and_apply(xsl, xml, params: {}, context: nil, adapter: nil,
                        **compile_options)
    sheet = Moxml::XSLT.compile(xsl, context: context, **compile_options)
    ctx = context || Moxml.new(adapter)
    sheet.apply_to_string(ctx.parse(xml), params: params)
  end

  def strip_declaration(output)
    output.sub(/\A<\?xml[^>]*\?>\r?\n/, "")
  end
end

RSpec.configure do |config|
  config.include XSLT2SpecHelpers
end
