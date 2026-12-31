<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="1.0">
  <xsl:output method="html" version="5.0" encoding="UTF-8"/>
  <xsl:template match="/">
    <html>
      <head><title>Catalog</title></head>
      <body>
        <h1>Catalog</h1>
        <ul>
          <xsl:for-each select="catalog/item">
            <li data-sku="{@sku}"><xsl:value-of select="."/> — <xsl:value-of select="@price"/></li>
          </xsl:for-each>
        </ul>
      </body>
    </html>
  </xsl:template>
</xsl:stylesheet>
