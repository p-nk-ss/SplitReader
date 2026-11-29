java.io.PrintWriter w = new java.io.PrintWriter("java-cases.txt");
for (int c = 0; c <= 0x10FFFF; c++) {
  if (c >= 0xD800 && c <= 0xDFFF) continue;
  int lo = Character.toLowerCase(c), up = Character.toUpperCase(c);
  if (lo != c || up != c) w.println(Integer.toHexString(c) + " " + Integer.toHexString(lo) + " " + Integer.toHexString(up));
}
w.close();
System.out.println("unicode version check: " + Character.getName(0x1F9CC));
/exit
