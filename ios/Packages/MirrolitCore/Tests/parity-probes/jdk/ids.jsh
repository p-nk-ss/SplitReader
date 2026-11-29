import org.jsoup.*;
import org.jsoup.parser.Parser;
import org.jsoup.nodes.*;
String[] ids = {"c'x", "c\"x", "c''x", "a\\b", "a(b", "a)b", "#x", "a=b", "a]b[", "[a]", "a b", "a,b", " x", "x\\]", "\\", "a'b'", "x:y", "-x"};
for (String id : ids) {
  String out;
  try {
    String xml = "<package><manifest><item id=\"" + id.replace("&","&amp;").replace("\"","&quot;") + "\" href=\"hit.png\"/><item id=\"a\" href=\"a.png\"/><item id=\"x\" href=\"x.png\"/></manifest></package>";
    Document doc = Jsoup.parse(xml, "", Parser.xmlParser());
    Element it = doc.selectFirst("item[id=" + id + "]");
    out = it == null ? "null" : it.attr("href");
  } catch (Exception e) { out = "EX " + e.getClass().getSimpleName(); }
  System.out.println("[" + id + "] -> " + out);
}
/exit
