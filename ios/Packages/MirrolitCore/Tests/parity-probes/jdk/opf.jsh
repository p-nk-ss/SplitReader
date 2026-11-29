import org.jsoup.*;
import org.jsoup.parser.Parser;
import org.jsoup.nodes.*;
String[] docs = {
 "<package><metadata><meta name=\"cover\"/></metadata><manifest><item id=\"a\" href=\"a.png\"/></manifest></package>",
 "<package><metadata><meta name=\"cover\" content=\"my cover\"/></metadata><manifest><item id=\"my cover\" href=\"a.png\"/></manifest></package>",
 "<package><metadata><meta name=\"cover\" content=\"c]x\"/></metadata><manifest><item id=\"c]x\" href=\"a.png\"/></manifest></package>",
 "<package><metadata><meta name=\"cover\" content=\"c'x\"/></metadata><manifest><item id=\"c'x\" href=\"a.png\"/></manifest></package>",
 "<package><metadata><meta name=\"COVER\" content=\"Img\"/></metadata><manifest><item id=\"img\" href=\"lower.png\"/><item id=\"Img\" href=\"upper.png\"/></manifest></package>",
 "<package><metadata><meta name=\"cover\" content=\" img \"/></metadata><manifest><item id=\"img\" href=\"a.png\"/></manifest></package>",
 "<package><manifest><item id=\"x\" properties=\"nav cover-image\" href=\"p.png\"/><item id=\"y\" properties=\"cover-images\" href=\"q.png\"/></manifest></package>",
 "<package><manifest><item id=\"y\" properties=\"COVER-IMAGE\" href=\"q.png\"/></manifest></package>",
 "<package><manifest><item id=\"Cover\" href=\"q.png\"/></manifest></package>",
 "<package><manifest><opf:item id=\"cover\" href=\"q.png\"/></manifest></package>",
 "<package><metadata><DC:Title>  Big &amp; <b>bold</b>\n title </DC:Title><title>plain</title></metadata></package>",
 "<package><metadata><title>plain</title><dc:title><![CDATA[a < b]]></dc:title></metadata></package>",
 "<package><metadata><opf:title>opf</opf:title></metadata></package>",
 "<package><metadata><dc:creator>A</dc:creator><creator>B</creator><dc:description>&lt;p&gt;Hi&lt;/p&gt;</dc:description></metadata></package>",
 "<package><metadata><dc:title>One</dc:title><dc:title>Two</dc:title></metadata><spine><itemref idref=\"a\" linear=\"NO\"/><itemref idref=\"b\" linear=\"no \"/><itemref IDREF=\"c\"/></spine></package>",
 "<package><metadata><meta name=\"cover\" content=\"a,b\"/></metadata><manifest><item id=\"a,b\" href=\"x.png\"/><item id=\"a\" href=\"a.png\"/></manifest></package>",
 "<package><metadata><meta name=\"cover\" content=\" x\"/></metadata><manifest><item id=\"x\" href=\"x.png\"/></manifest></package>",
};
String esc(String s){ if (s==null) return "null"; StringBuilder b=new StringBuilder(); for(char c: s.toCharArray()){ if(c<0x20||c>0x7e) b.append(String.format("\\u%04X",(int)c)); else b.append(c);} return b.toString(); }
String first(Document d, String q) { Element e = d.selectFirst(q); return e == null ? null : e.text(); }
int n = 0;
for (String s : docs) {
  String out;
  try {
    Document doc = Jsoup.parse(new java.io.ByteArrayInputStream(s.getBytes("UTF-8")), "UTF-8", "", Parser.xmlParser());
    String title = first(doc, "dc|title, dc\\:title"); if (title == null) title = first(doc, "title");
    String author = first(doc, "dc|creator, dc\\:creator"); if (author == null) author = first(doc, "creator");
    String desc = first(doc, "dc|description, dc\\:description"); if (desc == null) desc = first(doc, "description");
    String cover = null;
    Element ci = doc.selectFirst("item[properties~=cover-image]");
    if (ci != null) cover = ci.attr("href");
    if (cover == null) { Element m = doc.selectFirst("meta[name=cover]"); if (m != null) { String id = m.attr("content"); Element it = doc.selectFirst("item[id=" + id + "]"); if (it != null) cover = it.attr("href"); } }
    if (cover == null) { Element it = doc.selectFirst("item[id=cover], item[id=cover-image]"); if (it != null) cover = it.attr("href"); }
    StringBuilder sp = new StringBuilder(); for (Element e : doc.select("itemref")) if (!e.attr("linear").toLowerCase(java.util.Locale.ROOT).equals("no")) sp.append(e.attr("idref")).append(",");
    StringBuilder items = new StringBuilder(); for (Element e : doc.select("item")) items.append(e.attr("id")).append("=").append(e.attr("href")).append(",");
    out = "title=" + esc(title) + " author=" + esc(author) + " desc=" + esc(desc) + " cover=" + esc(cover) + " spine=" + sp + " items=" + items;
  } catch (Exception e) { out = "EX " + e.getClass().getSimpleName(); }
  System.out.println((n++) + ": " + out);
}
/exit
