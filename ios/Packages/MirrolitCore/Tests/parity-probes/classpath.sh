#!/bin/sh
# Sourced by the probe runners: the jars the app's parsers ran with, from the Gradle cache.
# Needs a JDK 17 (`jshell`, `javac`, `java` on the PATH) and one Android build of the app
# (`./gradlew :app:testDebugUnitTest` once), which fills ~/.gradle and app/build.
jar() { find "$HOME/.gradle" "$HOME/.m2" -name "$1" 2>/dev/null | head -1; }
REPO=$(cd "$(dirname "$0")/../../../../.." && pwd)
JSOUP=$(jar jsoup-1.17.2.jar)
KOTLIN=$(jar kotlin-stdlib-2.0.21.jar)
# The app's compiled Kotlin classes (HtmlChapterExtractor, SynopsisExtractor, Mobi*, util/*).
APP_CLASSES="$REPO/app/build/tmp/kotlin-classes/debug"
APP_CP="$JSOUP:$KOTLIN:$APP_CLASSES"
# MobiParser's class refers to android.content.Context: the SDK's stub jar lets it load (no Android
# code runs). ANDROID_HOME, or the Android Studio default.
ANDROID_JAR=$(ls "${ANDROID_HOME:-$HOME/Library/Android/sdk}"/platforms/*/android.jar 2>/dev/null | tail -1)
MOBI_CP="$APP_CP:$ANDROID_JAR"
# KXmlParser: Robolectric's instrumented android-all 14 plus the Robolectric 4.13 jars and guava.
ANDROID_ALL=$(jar 'android-all-instrumented-14-robolectric-10818077-i6.jar')
ROBO_CP=$(find "$HOME/.gradle/caches/modules-2/files-2.1/org.robolectric" -name '*-4.13.jar' 2>/dev/null | tr '\n' ':')
GUAVA=$(jar 'guava-33.3.1-jre.jar')
KXML_CP="$ANDROID_ALL:$ROBO_CP$GUAVA"
