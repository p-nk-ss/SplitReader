#!/bin/sh
# Re-runs a parity probe against the Android side (see PARITY.md, "Re-running a probe").
#   run.sh jsoup <cases-dir>      the app's HtmlChapterExtractor / SynopsisExtractor on every file
#                                 (*.bin: parse(bytes), the EPUB path; *.syn: synopsis; else parse(String))
#   run.sh mobi  <dir> <out.txt>  the app's MOBI pipeline on every file of <dir>, written to <out.txt>
#   run.sh kxml  <file.fb2>       KXmlParser's events, read as Fb2Parser reads them (kxml/Ev.java)
#   run.sh jsh   <script.jsh>     any other script here (JDK / Kotlin stdlib facts)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/classpath.sh"
case "$1" in
  jsoup) CASES="$2" jshell -R-Xss64m --class-path "$APP_CP" "$HERE/jsoup/run.jsh" ;;
  mobi)  CORPUS="$2" OUT="$3" jshell -R-Xss64m --class-path "$MOBI_CP" "$HERE/mobi/dump.jsh" ;;
  kxml)
    OUT=$(mktemp -d)
    javac -cp "$KXML_CP" -d "$OUT" "$HERE/kxml/Ev.java"
    java -cp "$KXML_CP:$OUT" Ev "$2" ;;
  jsh)   jshell --class-path "$APP_CP" "$2" ;;
  *) echo "usage: run.sh jsoup <dir> | mobi <dir> <out> | kxml <file> | jsh <script>" >&2; exit 2 ;;
esac
