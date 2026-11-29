import java.nio.charset.*;
String hex(byte[] b) { StringBuilder s = new StringBuilder(); for (byte x : b) s.append(String.format("%02x", x)); return s.toString(); }
String[] v = { "aGVsbG8=", "aGVsbG8", "aGVsbA", "aGVsbA=", "aGVsbA==", "aGVsbG8=x", "a", "ab", "abc", "=", "", "AAAA====", "AAAA=", "aGV-", "aGVsbG9=", "YQ==YQ==", "YQ", "YR==", "YQ=", "Y===", "QUJD", "QUJDRA", "QUJDRA=", "+/+/", "_-_-", "YQ==é", "YéQ=", "AA==", "AB==", "AAB=", "AAE=" };
for (String s : v) { String r; try { r = hex(java.util.Base64.getDecoder().decode(s)); } catch (Exception e) { r = "THROWS " + e.getMessage(); } System.out.println("\"" + s + "\" -> " + r); }
for (String n : new String[] { "UTF-8", "utf8", "UTF8", "unicode-1-1-utf-8", "Utf-8", "utf_8", "UTF-8 ", "windows-1251", "cp1251", "x-bogus", "" }) {
  String r; try { r = Charset.forName(n).name(); } catch (Exception e) { r = "THROWS " + e.getClass().getSimpleName(); } System.out.println("charset \"" + n + "\" -> " + r);
  try { new java.io.InputStreamReader(new java.io.ByteArrayInputStream(new byte[0]), n); System.out.println("  reader ok"); } catch (Exception e) { System.out.println("  reader THROWS " + e.getClass().getSimpleName()); }
}
/exit
