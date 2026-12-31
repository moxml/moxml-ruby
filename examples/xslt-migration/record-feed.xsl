<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet xmlns:xsl="http://www.w3.org/1999/XSL/Transform" version="2.0">
  <xsl:output method="xml" omit-xml-declaration="yes"/>
  <xsl:template match="/"><xsl:apply-templates select="*"/></xsl:template>
  <xsl:template match="record">
    <row id="{@id}" name="{normalize-space(name)}" amount="{normalize-space(amount)}"/>
  </xsl:template>
</xsl:stylesheet>
