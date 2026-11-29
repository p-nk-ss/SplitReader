// The JDK's single-byte tables as hex UTF-16 units, byte 0x00 to 0xFF (PARITY.md §2); compare
// with the dumps in KotlinTextTests.
byte[] b = new byte[256]; for (int i=0;i<256;i++) b[i]=(byte)i;
String s = new String(b, java.nio.charset.Charset.forName("windows-1252"));
StringBuilder sb = new StringBuilder(); for (char c : s.toCharArray()) sb.append(String.format("%04X", (int)c));
System.out.println(s.length()); System.out.println(sb);
String r = new String(b, java.nio.charset.Charset.forName("windows-1251"));
StringBuilder sr = new StringBuilder(); for (char c : r.toCharArray()) sr.append(String.format("%04X", (int)c));
System.out.println(sr);
String a = new String(b, java.nio.charset.StandardCharsets.US_ASCII);
StringBuilder sa = new StringBuilder(); for (char c : a.toCharArray()) sa.append(String.format("%04X", (int)c));
System.out.println(sa.substring(0x7E*4, 0x84*4));
/exit
