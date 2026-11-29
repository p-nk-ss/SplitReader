import java.io.*; import java.util.*; import java.util.zip.*;
// STORED entry whose name bytes are invalid UTF-8 (0xFF) and whose UTF-8 flag is NOT set
byte[] stored(byte[] nb, byte[] data, int flags) {
  CRC32 crc = new CRC32(); crc.update(data);
  ByteArrayOutputStream o = new ByteArrayOutputStream();
  java.util.function.IntConsumer sh = v -> { o.write(v & 0xFF); o.write((v >> 8) & 0xFF); };
  java.util.function.IntConsumer in = v -> { sh.accept(v & 0xFFFF); sh.accept((v >>> 16) & 0xFFFF); };
  in.accept(0x04034b50); sh.accept(20); sh.accept(flags); sh.accept(0); sh.accept(0); sh.accept(0);
  in.accept((int) crc.getValue()); in.accept(data.length); in.accept(data.length); sh.accept(nb.length); sh.accept(0);
  o.write(nb, 0, nb.length); o.write(data, 0, data.length);
  return o.toByteArray();
}
String readAll(byte[] zip) {
  StringBuilder sb = new StringBuilder();
  try (ZipInputStream z = new ZipInputStream(new ByteArrayInputStream(zip))) {
    ZipEntry e; byte[] buf = new byte[8192];
    while ((e = z.getNextEntry()) != null) {
      long n = 0; int r; while ((r = z.read(buf)) >= 0) n += r;
      sb.append("[" + e.getName() + " read=" + n + "]");
    }
  } catch (Exception ex) { sb.append(" EXC " + ex); }
  return sb.toString();
}
System.out.println("bad utf8 name, flag 0: " + readAll(stored(new byte[]{'a', (byte)0xFF, '.', 'x'}, "hi".getBytes(), 0)));
System.out.println("cafe latin1 name e9, flag 0: " + readAll(stored(new byte[]{'c','a','f',(byte)0xE9}, "hi".getBytes(), 0)));
System.out.println("utf8 name flag 0: " + readAll(stored("café".getBytes("UTF-8"), "hi".getBytes(), 0)));
/exit
