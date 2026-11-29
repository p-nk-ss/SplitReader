import org.xmlpull.v1.*;
import java.io.*;

/** Mirrors Fb2Parser.readDocument's loop on KXmlParser and prints each event. */
public class Ev {
  static String esc(String s){ if(s==null) return "null"; StringBuilder b=new StringBuilder("\"");
    for(char c: s.toCharArray()){ if(c<0x20||c>0x7e) b.append(String.format("\\u%04X",(int)c)); else if(c=='"') b.append("\\\""); else b.append(c);} return b.append('"').toString(); }
  public static void main(String[] a) throws Exception {
    // Robolectric's instrumented android-all needs a ClassHandler; no shadows => the real code runs.
    java.lang.reflect.Field fh = org.robolectric.internal.bytecode.RobolectricInternals.class.getDeclaredField("classHandler");
    fh.setAccessible(true);
    fh.set(null, new org.robolectric.internal.bytecode.ShadowWrangler(
        org.robolectric.internal.bytecode.ShadowMap.createFromShadowProviders(java.util.List.of()),
        org.robolectric.sandbox.ShadowMatcher.MATCH_ALL,
        new org.robolectric.internal.bytecode.Interceptors()));
    java.lang.reflect.Field fi = org.robolectric.internal.bytecode.RobolectricInternals.class.getDeclaredField("shadowInvalidator");
    fi.setAccessible(true);
    fi.set(null, new org.robolectric.internal.bytecode.ShadowInvalidator());
    java.lang.reflect.Field fl = org.robolectric.internal.bytecode.RobolectricInternals.class.getDeclaredField("classLoader");
    fl.setAccessible(true);
    fl.set(null, Ev.class.getClassLoader());
    boolean quiet = a.length > 1 && a[1].equals("q");
    InputStream in = new FileInputStream(a[0]);
    XmlPullParserFactory f = XmlPullParserFactory.newInstance(); f.setNamespaceAware(false);
    XmlPullParser p = f.newPullParser(); p.setInput(in, null);
    System.out.println("class " + p.getClass().getName() + " enc=" + p.getInputEncoding());
    int n = 0;
    try {
    int t = p.getEventType();
    while (t != XmlPullParser.END_DOCUMENT) {
      n++;
      if (!quiet) {
      if (t == XmlPullParser.START_TAG) {
        String href=null; for(int i=0;i<p.getAttributeCount();i++){ if(p.getAttributeName(i).endsWith("href")){ href=p.getAttributeValue(i); break;} }
        System.out.println("S " + esc(p.getName()) + " href=" + esc(href) + " id=" + esc(p.getAttributeValue(null,"id")));
      } else if (t == XmlPullParser.TEXT) System.out.println("T " + esc(p.getText()));
      else if (t == XmlPullParser.END_TAG) System.out.println("E " + esc(p.getName()));
      else System.out.println("? " + t);
      }
      t = p.next();
    }
    System.out.println("END_DOCUMENT events=" + n);
    } catch (Throwable e) { System.out.println("EXC after " + n + " events: " + e.getClass().getName() + ": " + e.getMessage()); }
  }
}
