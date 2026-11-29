import java.util.regex.*;
Pattern p = Pattern.compile("\\.part-[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$");
String u = "a.jpg.part-0123abcd-0123-4567-89ab-0123456789AB";
System.out.println("plain: " + p.matcher(u).find());
System.out.println("trailing LF: " + p.matcher(u + "\n").find());
System.out.println("trailing CRLF: " + p.matcher(u + "\r\n").find());
System.out.println("trailing CR: " + p.matcher(u + "\r").find());
System.out.println("trailing U+0085: " + p.matcher(u + "\u0085").find());
System.out.println("trailing U+2028: " + p.matcher(u + " ").find());
System.out.println("two LF: " + p.matcher(u + "\n\n").find());
System.out.println("suffix x: " + p.matcher(u + "x").find());
System.out.println("sanitize: [" + "a𠀋b é/..".replaceAll("[^A-Za-z0-9._-]", "_") + "]");
System.out.println("uuid: " + java.util.UUID.randomUUID());
/exit
