"""Adds the yt-dlp library (youtubedl-android) with ffmpeg, and what it needs:
native libraries unpacked on install, keep rules. Run after `flutter create`
and after patch_archive.py."""
import os
import sys

for path, kind in (("android/app/build.gradle.kts", "kts"),
                   ("android/app/build.gradle", "groovy")):
    if os.path.exists(path):
        break
else:
    sys.exit("android/app/build.gradle(.kts) not found")

V = "0.18.1"
libs = [f"io.github.junkfood02.youtubedl-android:library:{V}"]
s = open(path, encoding="utf-8").read()
if "youtubedl-android" in s:
    print("already patched")
    sys.exit(0)

if kind == "kts":
    s += "\ndependencies {\n" + "".join(
        f'    implementation("{l}")\n' for l in libs) + "}\n"
    s += "\nandroid {\n    packaging {\n        jniLibs {\n            useLegacyPackaging = true\n        }\n    }\n}\n"
else:
    s += "\ndependencies {\n" + "".join(
        f"    implementation '{l}'\n" for l in libs) + "}\n"
    s += "\nandroid {\n    packagingOptions {\n        jniLibs {\n            useLegacyPackaging = true\n        }\n    }\n}\n"
open(path, "w", encoding="utf-8").write(s)

# unpack native libraries when installing (yt-dlp runs python from them)
mf = "android/app/src/main/AndroidManifest.xml"
x = open(mf, encoding="utf-8").read()
if "extractNativeLibs" not in x:
    x = x.replace("<application", '<application android:extractNativeLibs="true"', 1)
    open(mf, "w", encoding="utf-8").write(x)

# keep rules (appended to the file patch_archive.py wrote)
pro = "android/app/proguard-sdm.pro"
with open(pro, "a") as f:
    f.write("-keep class com.yausername.** { *; }\n"
            "-keep class com.fasterxml.jackson.** { *; }\n"
            "-keep class org.apache.commons.io.** { *; }\n")
print("yt-dlp library added")
