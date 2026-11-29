import com.example.splitreader.domain.parser.*;
String esc(String s) { StringBuilder b = new StringBuilder(); for (char c : s.toCharArray()) { if (c >= 0x20 && c < 0x7f) b.append(c); else b.append(String.format("\\u%04X", (int)c)); } return b.toString(); }
void show(String label, String html) { java.util.List<String> r = MobiChapterSplitter.INSTANCE.split(html); StringBuilder b = new StringBuilder(label + " -> " + r.size() + ":"); for (String s : r) b.append(" [").append(esc(s)).append("]"); System.out.println(b); }
show("kelvin pagebreak", "<p>a</p><mbp:pagebreaK/><p>b</p>");
show("long s always", "<p>a</p><div style=\"page-break-before:alwayſ\">b</div>");
show("upper", "<p>a</p><MBP:PAGEBREAK/><p>b</p>");
show("nbsp after <", "<p>a</p>< mbp:pagebreak/><p>b</p>");
show("tab after <", "<p>a</p><\tmbp:pagebreak/><p>b</p>");
show("vt after <", "<p>a</p><\u000Bmbp:pagebreak/><p>b</p>");
show("u2028 after <", "<p>a</p>< mbp:pagebreak/><p>b</p>");
show("e-acute after", "<p>a</p><mbp:pagebreaké/><p>b</p>");
show("combining after", "<p>a</p><mbp:pagebreaḱ/><p>b</p>");
show("digit after", "<p>a</p><mbp:pagebreak1/><p>b</p>");
show("arabic digit after", "<p>a</p><mbp:pagebreak٣/><p>b</p>");
show("underscore after", "<p>a</p><mbp:pagebreak_/><p>b</p>");
show("hyphen after", "<p>a</p><mbp:pagebreak-x/><p>b</p>");
show("nonbmp letter after", "<p>a</p><mbp:pagebreak𠀋/><p>b</p>");
show("emoji after", "<p>a</p><mbp:pagebreak😀/><p>b</p>");
show("end of input", "<p>a</p><mbp:pagebreak");
show("no gt", "<p>a</p><mbp:pagebreak/ <p>b");
show("always-cased", "<p>a</p><div style=\"PAGE-BREAK-BEFORE : ALWAYS\">b</div>");
show("nbsp colon", "<p>a</p><div style=\"page-break-before :always\">b</div>");
show("alwaysX", "<p>a</p><div style=\"page-break-before:alwaysx\">b</div>");
show("leftright", "<p>a</p><div style=\"page-break-before:left;x\">b</div><p>c</p><span style='page-break-before: right'>d</span>");
show("two in tag", "<p>a</p><div style=\"page-break-before:avoid; page-break-before:always\">b</div>");
show("newline in tag", "<p>a</p><div\nstyle=\"page-break-before:\nalways\"\n>b</div>");
show("nested lt", "<p>a</p><x <div style=\"page-break-before:always\">b</div>");
show("h1 plain", "<h1>A</h1><p>a</p><h1>B</h1>");
show("h nbsp", "<h1>A</h1><p>a</p>< h1>B</h1>");
show("H upper", "<H1>A</H1><p>a</p><H1 class=x>B</H1>");
show("h1/", "<h1/>A<p>a</p><h1>B</h1>");
show("h1x", "<h1x>A</h1x><p>a</p><h1x>B</h1x>");
show("h1 nbsp after", "<h1 >A</h1><p>a</p><h1 >B</h1>");
show("h1 ff after", "<h1\f>A</h1><p>a</p><h1\f>B</h1>");
show("h2 lead", "  <h2>A</h2> <p>a</p> <h2>B</h2> ");
show("empty", "");
show("blank", "   ");
show("only breaks", "<mbp:pagebreak/><mbp:pagebreak/>");
show("one break", "<p>a</p><mbp:pagebreak/>");
show("nbsp trim", " <p>a</p> <mbp:pagebreak/> <p>b</p>\u0085");
show("lt space many", "<p>a</p><   \r\n mbp:pagebreak/><p>b</p>");
show("ascii ws mixed", "<h3>A</h3>x<\nh3\n>B");
show("kelvin in break word", "<p>a</p><div style=\"page-breaK-before:always\">b</div>");
show("1 frag blank rest", "<p>a</p><mbp:pagebreak/>  ");
/exit
