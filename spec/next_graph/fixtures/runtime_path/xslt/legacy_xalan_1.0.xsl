<?xml version="1.0" encoding="UTF-8"?>
<!-- Legacy Metanorma flavor stylesheet pattern: the Xalan Java extensions
     (xalan:nodeset / java:toUpperCase) the legacy 1.0 flavor stylesheets
     depend on. The native XSLT engine reports the unsupported extension
     function; metanorma 2.0 stylesheets replace these with standard XSLT/XPath. -->
<xsl:stylesheet version="1.0"
  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
  xmlns:xalan="http://xml.apache.org/xalan"
  xmlns:java="http://xml.apache.org/xalan/java"
  xmlns:mn="https://www.metanorma.org/ns/standoc"
  exclude-result-prefixes="java xalan">

  <xsl:template match="/">
    <xsl:variable name="titles">
      <xsl:for-each select="//mn:clause/mn:title">
        <title><xsl:value-of select="."/></title>
      </xsl:for-each>
    </xsl:variable>
    <out>
      <xsl:for-each select="xalan:nodeset($titles)/title">
        <t><xsl:value-of select="java:toUpperCase(java:java.lang.String.new(string(.)))"/></t>
      </xsl:for-each>
    </out>
  </xsl:template>
</xsl:stylesheet>
