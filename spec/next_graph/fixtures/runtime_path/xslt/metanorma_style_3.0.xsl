<?xml version="1.0" encoding="UTF-8"?>
<!-- Metanorma-style XSLT 3.0 stylesheet: sequence constructors, perform-sort,
     FLWOR / order-by and grouping, run on the native Leptris XSLT engine. -->
<xsl:stylesheet version="3.0"
  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
  xmlns:mn="https://www.metanorma.org/ns/standoc">

  <xsl:output method="xml" omit-xml-declaration="yes"/>

  <xsl:template match="/">
    <index>
      <ids>
        <xsl:value-of select="string-join((for $c in //mn:clause order by @id return string($c/@id)), ',')"/>
      </ids>
      <sorted>
        <xsl:perform-sort select="//mn:clause/mn:title">
          <xsl:sort select="."/>
        </xsl:perform-sort>
      </sorted>
      <sequence>
        <xsl:sequence select="(1 to 3)"/>
      </sequence>
      <groups>
        <xsl:for-each-group select="//mn:p" group-by="local-name(.)">
          <group key="{current-grouping-key()}" count="{count(current-group())}"/>
        </xsl:for-each-group>
      </groups>
    </index>
  </xsl:template>
</xsl:stylesheet>
