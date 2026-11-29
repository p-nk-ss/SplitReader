import java.nio.file.*;
Path d = Files.createTempDirectory("mv");
Path temp = d.resolve("t"); Files.writeString(temp, "new");
Path dir = d.resolve("a.jpg"); Files.createDirectories(dir); Files.writeString(dir.resolve("keep"), "x");
try { Files.move(temp, dir, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE); System.out.println("nonempty dir: moved"); }
catch (Exception e) { System.out.println("nonempty dir: " + e); }
System.out.println("dir still dir: " + Files.isDirectory(dir) + ", keep: " + Files.exists(dir.resolve("keep")) + ", temp left: " + Files.exists(temp));
Path empty = d.resolve("b.jpg"); Files.createDirectories(empty);
try { Files.move(temp, empty, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE); System.out.println("empty dir: moved, isFile=" + Files.isRegularFile(empty)); }
catch (Exception e) { System.out.println("empty dir: " + e); }
Path f = d.resolve("c.jpg"); Files.writeString(f, "old"); Path t2 = d.resolve("t2"); Files.writeString(t2, "new2");
Files.move(t2, f, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE); System.out.println("file: " + Files.readString(f));
/exit
