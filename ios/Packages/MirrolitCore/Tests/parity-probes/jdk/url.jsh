String esc(String s){ StringBuilder b=new StringBuilder(); for(char c: s.toCharArray()){ if(c<0x20||c>0x7e) b.append(String.format("\\u%04X",(int)c)); else b.append(c);} return b.toString(); }
String[] cases = {"a%20b","a+b","%E2%82%AC.png","%zz","%","100%","%4","%e","%C3","%C3x","%-1","%+1","%+f","%٣٣","%ＡＡ","%ａ1","%😀","caf%C3%A9 %ED%A0%80x","%41%","a%2","%%41","%F0%9F%98","%c3%a9"};
for (String c : cases) { String r; try { r = "OK:"+esc(java.net.URLDecoder.decode(c, "UTF-8")); } catch (Exception e) { r = "EX:"+e.getClass().getSimpleName(); } System.out.println(esc(c)+" -> "+r); }
String[][] ci = {{"META-INF/container.xml","meta-inf/CONTAINER.XML"},{"ǅ","ǆ"},{"ß","SS"},{"İ","i"},{"ı","I"},{"K","K"},{"𐐀","𐐨"},{"σ","ς"}};
for (String[] p : ci) System.out.println(esc(p[0])+" eqIC "+esc(p[1])+" = "+p[0].equalsIgnoreCase(p[1]));
/exit
