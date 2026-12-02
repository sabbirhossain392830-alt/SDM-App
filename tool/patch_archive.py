"""Adds the Android libraries that open .7z (commons-compress + xz) and .rar
(junrar) files, and the R8 keep rules for them. Run after `flutter create`."""
import os
import re
import sys

PRO = "proguard-sdm.pro"
RULES = """-dontwarn **
-keep class com.github.junrar.** { *; }
-keep class org.apache.commons.compress.archivers.sevenz.** { *; }
-keep class org.apache.commons.compress.utils.** { *; }
-keep class org.tukaani.xz.** { *; }
"""
for path, kind in (("android/app/build.gradle.kts", "kts"),
                   ("android/app/build.gradle", "groovy")):
    if os.path.exists(path):
        break
else:
    sys.exit("android/app/build.gradle(.kts) not found")

s = open(path, encoding="utf-8").read()
if "commons-compress" in s:
    print("already patched")
    sys.exit(0)

libs = ["org.apache.commons:commons-compress:1.21",
        "org.tukaani:xz:1.9",
        "com.github.junrar:junrar:7.5.5"]
if kind == "kts":
    block = "\ndependencies {\n" + "".join(
        f'    implementation("{l}")\n' for l in libs) + "}\n"
    pf = f'proguardFiles("{PRO}")'
else:
    block = "\ndependencies {\n" + "".join(
        f"    implementation '{l}'\n" for l in libs) + "}\n"
    pf = f"proguardFiles '{PRO}'"

m = re.search(r"\brelease\s*\{", s)
if m:
    s = s[:m.end()] + "\n            " + pf + s[m.end():]
else:
    print("release block not found: keep rules not linked")
s += block
open(path, "w", encoding="utf-8").write(s)
open("android/app/" + PRO, "w").write(RULES)
print("archive libraries added to", path)
