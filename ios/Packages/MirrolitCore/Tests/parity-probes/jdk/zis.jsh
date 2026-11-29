import java.io.*; import java.util.*; import java.util.zip.*;
String readAll(byte[] zip) {
  StringBuilder sb = new StringBuilder();
  try (ZipInputStream z = new ZipInputStream(new ByteArrayInputStream(zip))) {
    ZipEntry e; byte[] buf = new byte[8192];
    while ((e = z.getNextEntry()) != null) {
      long n = 0; int r; while ((r = z.read(buf)) >= 0) n += r;
      sb.append("[" + e.getName() + " dir=" + e.isDirectory() + " size=" + e.getSize() + " read=" + n + "]");
    }
  } catch (Exception ex) { sb.append(" EXC " + ex); }
  return sb.toString();
}
byte[] deflated(String name, byte[] data) throws Exception {
  ByteArrayOutputStream b = new ByteArrayOutputStream();
  try (ZipOutputStream z = new ZipOutputStream(b)) { z.putNextEntry(new ZipEntry(name)); z.write(data); z.closeEntry(); }
  return b.toByteArray();
}
byte[] deflatedSized(String name, byte[] data, int fakeSize) throws Exception {
  Deflater d = new Deflater(Deflater.DEFAULT_COMPRESSION, true); d.setInput(data); d.finish();
  ByteArrayOutputStream c = new ByteArrayOutputStream(); byte[] buf = new byte[8192];
  while (!d.finished()) { int n = d.deflate(buf); c.write(buf, 0, n); }
  byte[] comp = c.toByteArray(); CRC32 crc = new CRC32(); crc.update(data);
  ByteArrayOutputStream o = new ByteArrayOutputStream();
  java.util.function.IntConsumer sh = v -> { o.write(v & 0xFF); o.write((v >> 8) & 0xFF); };
  java.util.function.IntConsumer in = v -> { sh.accept(v & 0xFFFF); sh.accept((v >>> 16) & 0xFFFF); };
  byte[] nb = name.getBytes("UTF-8");
  in.accept(0x04034b50); sh.accept(20); sh.accept(0); sh.accept(8); sh.accept(0); sh.accept(0);
  in.accept((int) crc.getValue()); in.accept(comp.length); in.accept(fakeSize); sh.accept(nb.length); sh.accept(0);
  o.write(nb, 0, nb.length); o.write(comp, 0, comp.length);
  return o.toByteArray();
}
System.out.println("garbage: " + readAll("not a zip at all, just text".getBytes()));
System.out.println("empty file: " + readAll(new byte[0]));
System.out.println("evil name: " + readAll(deflated("../evil.xhtml", "x".getBytes())));
System.out.println("zero-length: " + readAll(deflated("z.xhtml", new byte[0])));
System.out.println("dir entry: " + readAll(deflated("OEBPS/", new byte[0])));
System.out.println("declared 10, real 2MB: " + readAll(deflatedSized("big.html", new byte[2*1024*1024], 10)));
System.out.println("declared 10, real 100: " + readAll(deflatedSized("small.html", new byte[100], 10)));
System.out.println("declared 100, real 100 (no CD): " + readAll(deflatedSized("ok.html", new byte[100], 100)));
byte[] two = deflated("a.xhtml", "hello".getBytes());
System.out.println("truncated CD (local headers only): " + readAll(Arrays.copyOf(two, 40)));
/exit
