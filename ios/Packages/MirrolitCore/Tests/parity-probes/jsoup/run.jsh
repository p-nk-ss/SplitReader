import com.example.splitreader.domain.parser.*;
import java.nio.file.*;
String esc(String s){ StringBuilder b=new StringBuilder(); for (char c: s.toCharArray()){ if (c<0x20||c>0x7e) b.append(String.format("\\u%04X",(int)c)); else b.append(c);} return b.toString(); }
void show(String label, HtmlChapterExtractor.Result r){ System.out.println("== "+label+": heading="+(r.getHeadingTitle()==null?"null":"["+esc(r.getHeadingTitle())+"]")); for (String p: r.getPreHeadingParagraphs()) System.out.println("  pre["+esc(p)+"]"); for (String p: r.getEpigraphParagraphs()) System.out.println("  epi["+esc(p)+"]"); for (String p: r.getMainParagraphs()) System.out.println("  main["+esc(p)+"]"); for (var i: r.getImageRefs()) System.out.println("  img "+i.getSrc()+"@"+i.getAnchorParagraph()+(i.getInLegacyLayout()?" legacy":"")); }
var dir = Paths.get(System.getenv("CASES"));
try (var s = Files.list(dir)) { for (var p : s.sorted().toList()) { String n = p.getFileName().toString(); byte[] b = Files.readAllBytes(p); try { if (n.endsWith(".bin")) show(n, HtmlChapterExtractor.INSTANCE.parse(b)); else if (n.endsWith(".syn")) System.out.println("== "+n+": ["+esc(String.valueOf(SynopsisExtractor.INSTANCE.normalize(new String(b, "UTF-8"))))+"]"); else show(n, HtmlChapterExtractor.INSTANCE.parse(new String(b, "UTF-8"))); } catch (Exception e) { System.out.println("== "+n+": THROWS "+e); } } }
/exit
