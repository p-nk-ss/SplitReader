import com.example.splitreader.domain.parser.*;
import com.example.splitreader.domain.model.*;
import java.nio.file.*;
import java.nio.charset.*;
import java.lang.reflect.*;
String esc(String s) { if (s == null) return "null"; StringBuilder b = new StringBuilder(); for (char c : s.toCharArray()) { if (c >= 0x20 && c < 0x7f && c != '\\') b.append(c); else b.append(String.format("\\u%04X", (int)c)); } return b.toString(); }
String hex(byte[] d) throws Exception { StringBuilder b = new StringBuilder(); for (byte x : java.security.MessageDigest.getInstance("SHA-256").digest(d)) b.append(String.format("%02x", x)); return b.toString(); }
MobiParser P = new MobiParser();
Method mExth = MobiParser.class.getDeclaredMethod("parseExth", byte[].class, int.class); mExth.setAccessible(true);
Method mFull = MobiParser.class.getDeclaredMethod("readFullName", byte[].class, Charset.class); mFull.setAccessible(true);
Method mPdb = MobiParser.class.getDeclaredMethod("pdbDisplayName", byte[].class); mPdb.setAccessible(true);
Method mCh = MobiParser.class.getDeclaredMethod("buildChapters", String.class); mCh.setAccessible(true);
Object call(Method m, Object... a) throws Throwable { try { return m.invoke(P, a); } catch (InvocationTargetException e) { throw e.getCause(); } }
String kind(Throwable t) {
  if (t instanceof com.example.splitreader.domain.parser.util.BookTooLargeException) return "TOOLARGE " + t.getMessage();
  if (t.getClass() == IllegalStateException.class) return "ISE " + t.getMessage();
  if (t instanceof IndexOutOfBoundsException || t instanceof IllegalArgumentException) return "OOB";
  return "OTHER " + t;
}
String run(byte[] bytes) throws Exception {
  StringBuilder o = new StringBuilder();
  try {
    MobiCodec C = MobiCodec.INSTANCE;
    MobiFile pdb = new MobiFile(bytes);
    if (pdb.getRecordCount() < 1) throw new IllegalStateException("Invalid MOBI: no records");
    byte[] rec0 = pdb.record(0);
    int compression = C.u16(rec0, 0); int textRecordCount = C.u16(rec0, 8); int encryption = C.u16(rec0, 12);
    if (encryption != 0) throw new IllegalStateException("This MOBI is DRM-protected and can't be opened.");
    if (compression == 17480) throw new IllegalStateException("This MOBI uses HUFF/CDIC compression, which isn't supported yet.");
    boolean has = rec0.length >= 20 && new String(rec0, 16, 4, StandardCharsets.US_ASCII).equals("MOBI");
    int mhl = has ? (int) C.u32(rec0, 20) : 0;
    int fv = has && rec0.length >= 40 ? (int) C.u32(rec0, 36) : 6;
    if (fv >= 8) throw new IllegalStateException("This looks like an AZW3/KF8 file, which isn't supported yet.");
    int te = has ? (int) C.u32(rec0, 28) : 1252;
    Charset cs = te == 65001 ? StandardCharsets.UTF_8 : Charset.forName("windows-1252");
    int fii = has && mhl >= 0x70 ? (int) C.u32(rec0, 108) : -1;
    int edf = has && mhl >= 0xE4 ? C.u16(rec0, 0xF2) : 0;
    @SuppressWarnings("unchecked") java.util.Map<Integer, String> exth = has && (C.u32(rec0, 0x80) & 0x40L) != 0L ? (java.util.Map<Integer, String>) call(mExth, rec0, 16 + mhl) : java.util.Map.of();
    int last = Math.min(textRecordCount, pdb.getRecordCount() - 1);
    byte[] text = C.decompressText(i -> pdb.record(i), last, compression, edf, 300L * 1024 * 1024, () -> kotlin.Unit.INSTANCE);
    String html = new String(text, cs);
    String fullName = has ? (String) call(mFull, rec0, cs) : null;
    String title = exth.get(503) != null ? exth.get(503) : fullName != null ? fullName : (String) call(mPdb, bytes);
    if (title == null) title = "Unknown";
    String author = exth.get(100) != null ? exth.get(100) : "Unknown";
    @SuppressWarnings("unchecked") java.util.List<Chapter> chapters = (java.util.List<Chapter>) call(mCh, html);
    if (chapters.isEmpty()) throw new IllegalStateException("No readable text found in MOBI file");
    String cover = "none";
    Integer coverOffset = exth.get(201) == null ? null : kotlin.text.StringsKt.toIntOrNull(exth.get(201));
    if (coverOffset != null && fii >= 0) {
      int recIndex = fii + coverOffset;
      if (recIndex >= 0 && recIndex < pdb.getRecordCount()) {
        try {
          byte[] img = pdb.record(recIndex);
          String ext = (img.length >= 3 && (img[0] & 0xFF) == 0xFF && (img[1] & 0xFF) == 0xD8) ? "jpg"
            : (img.length >= 4 && (img[0] & 0xFF) == 0x89 && img[1] == 'P') ? "png"
            : (img.length >= 3 && img[0] == 'G' && img[1] == 'I') ? "gif" : "jpg";
          cover = ext + " " + hex(img);
        } catch (Exception e) { cover = "lost"; }
      }
    }
    java.util.List<String> all = new java.util.ArrayList<>(); for (Chapter c : chapters) all.addAll(c.getParagraphs());
    String synopsis = SynopsisExtractor.INSTANCE.build(exth.get(103), all);
    o.append("OK title=").append(esc(title)).append(" author=").append(esc(author)).append(" cover=").append(cover).append("\nsynopsis=").append(esc(synopsis)).append("\n");
    for (Chapter c : chapters) {
      o.append("CH ").append(c.getIndex()).append(" ").append(esc(c.getTitle())).append(" epi=").append(c.getEpigraphCount()).append(" n=").append(c.getParagraphs().size()).append("\n");
      for (String p : c.getParagraphs()) o.append("P ").append(esc(p)).append("\n");
    }
  } catch (Throwable t) { o.setLength(0); o.append("FAIL ").append(kind(t)).append("\n"); }
  return o.toString();
}
Path corpus = Paths.get(System.getenv("CORPUS"));
StringBuilder all = new StringBuilder();
java.util.List<Path> files = new java.util.ArrayList<>();
try (var s = Files.list(corpus)) { s.sorted().forEach(files::add); }
for (Path f : files) all.append("== ").append(f.getFileName()).append("\n").append(run(Files.readAllBytes(f)));
Files.writeString(Paths.get(System.getenv("OUT")), all.toString());
System.out.println("done " + files.size());
/exit
