<?xml version="1.0" encoding="UTF-8"?>
<!-- Metanorma-style XSLT 2.0 stylesheet: the construct mix the Metanorma
     flavor stylesheets use (keys, named templates, xsl:function helpers,
     grouping, xsl:number, attribute sets, modes). It runs on the pure-Ruby
     Moxml XSLT 2.0/3.0 lane without a native XSLT processor. -->
<xsl:stylesheet version="2.0"
  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
  xmlns:mn="https://www.metanorma.org/ns/standoc"
  xmlns:fo="http://www.w3.org/1999/XSL/Format">

  <xsl:output method="xml" omit-xml-declaration="yes"/>

  <xsl:key name="clause-by-id" match="mn:clause" use="@id"/>

  <xsl:function name="mn:slug" xmlns:mn="https://www.metanorma.org/ns/standoc">
    <xsl:param name="text"/>
    <xsl:sequence select="lower-case(normalize-space($text))"/>
  </xsl:function>

  <xsl:attribute-set name="clause-attrs">
    <xsl:attribute name="class">clause</xsl:attribute>
  </xsl:attribute-set>

  <xsl:template match="/">
    <fo:root xmlns:fo="http://www.w3.org/1999/XSL/Format">
      <fo:titles>
        <xsl:for-each select="//mn:clause">
          <fo:title id="{@id}" slug="{mn:slug(mn:title)}">
            <xsl:apply-templates select="mn:title" mode="label"/>
            <xsl:text>: </xsl:text>
            <xsl:value-of select="mn:title"/>
          </fo:title>
        </xsl:for-each>
      </fo:titles>
      <fo:groups>
        <xsl:for-each-group select="//mn:clause" group-by="@obligation">
          <xsl:call-template name="group">
            <xsl:with-param name="key" select="current-grouping-key()"/>
            <xsl:with-param name="count" select="count(current-group())"/>
          </xsl:call-template>
        </xsl:for-each-group>
      </fo:groups>
      <fo:lookup>
        <xsl:value-of select="key('clause-by-id', 'clause-2')/mn:title"/>
      </fo:lookup>
    </fo:root>
  </xsl:template>

  <xsl:template name="group">
    <xsl:param name="key"/>
    <xsl:param name="count"/>
    <fo:group obligation="{$key}" count="{$count}"/>
  </xsl:template>

  <xsl:template match="mn:title" mode="label">
    <xsl:number level="any" count="mn:clause"/>
  </xsl:template>

  <xsl:template match="mn:clause">
    <fo:clause xsl:use-attribute-sets="clause-attrs">
      <xsl:value-of select="mn:title"/>
    </fo:clause>
  </xsl:template>
</xsl:stylesheet>
