#!/usr/bin/env python3
"""Generate ReaPack index.xml from git.
Install path = Scripts/<index name>/<category>/<file>; "../" may climb to the index-name folder,
so root scripts land in Scripts/Lyx Scripts/ exactly like the hand-copied folder (same action IDs). Run after committing; commit index.xml afterwards.
Version of each package = date of the last commit touching that file, so editing + committing
a script is enough to make ReaPack offer an update. No header comments needed in scripts."""
import re, subprocess, sys
from pathlib import Path
from datetime import datetime, timezone
from urllib.parse import quote
from xml.sax.saxutils import escape, quoteattr

REPO = "Lyx-1994/Lyx-Scripts"
SKIP = re.compile(r"Test|Temp|^Script-")  # ponytail: name filter, move to a list file if it grows
# personal drafts / unfinished: stay in the local folder, not published
PRIVATE = {"Lyx_Add number in drum map.lua",
           "Lyx_Track versions alternative-move selected item(s) to comp track.lua"}

DONATE = ""  # PayPal.Me link: shows a Donate button in ReaPack's About dialog once filled in
WEBSITE = f"https://github.com/{REPO}"
ABOUT = (r"{\rtf1 {\fonttbl {\f0 Helvetica;}} \f0\fs24 "
         r"Lyx Scripts: fast everyday editing and MIDI tools for REAPER, with a shared GUI theme.\par\par "
         r"Install every _Lyx_ library package too: the scripts need them.\par "
         r"Read the README on the website link for requirements and highlights.}")

def git(*a): return subprocess.check_output(["git", *a], text=True)

# renamed scripts keep their old ReaPack package name, so a sync updates them in place (shown under the new name).
# map lives in the fixer script that also re-points shortcuts: tools/Lyx_Fix renamed scripts (2026-12).lua
OLD_NAME = {new: old for old, new in re.findall(r'\{ "([^"]+)", "([^"]+)" \}',
            next(Path("tools").glob("Lyx_Fix renamed scripts (2026-12).*")).read_text(encoding="utf-8"))}

# Update notes shown by ReaPack: the "[New] / [Fix] / [Improve] / [Remove]" lines under @changelog at the top of a script.
# Third-party scripts with other changelog styles are left out. Replace the lines on every release (only the latest version is indexed).
def changelog(f, h):
    head = git("show", f"{h}:{f}")[:8000]
    if "@changelog" not in head: return []
    notes = re.findall(r"^[ \t-]*(\[(?:New|Fix|Improve|Remove)\] .+?)[ \t]*$", head.split("@changelog", 1)[1], re.M)
    return ["        <changelog><![CDATA[" + "\n".join(notes).replace("]]>", "]] >") + "]]></changelog>"] if notes else []

# Private code lives between LYX_PRIVATE markers; the git clean filter strips it on add.
# ponytail: the filter is per-clone config (git config filter.lyxprivate.clean ...), this catches a clone without it.
if subprocess.run(["git", "grep", "--cached", "-q", "LYX_PRIVATE_" + "BEGIN", "--", "*.lua"]).returncode == 0:
    sys.exit("Private code reached the index: set up filter.lyxprivate, then git add --renormalize .")

files = [f for f in git("ls-files", "-z").split("\0") if f]
modes = {l.split("\t", 1)[1]: l.split()[0] for l in git("ls-files", "-s", "-z").split("\0") if l}

def pick(f):
    if modes.get(f) not in ("100644", "100755") or not f.endswith(".lua") or SKIP.search(f.rsplit("/", 1)[-1]):
        return None
    name = f.rsplit("/", 1)[-1]
    if name in PRIVATE: return None
    if f.startswith("MIDI Editor/") and f.count("/") == 1: return ("MIDI Editor", "midi_editor")
    if f.startswith("_lib/") and f.count("/") == 1 and name.startswith("_Lyx_"):
        return ("Main", None)  # library: installed, no action
    if "/" in f: return None
    if name.startswith("Lyx_"): return ("Main", "main")
    return None

# Folder tools: one package each, every published file of the folder installed beside the main
# script (same layout as the local folder). Version = last commit touching any of those files.
BUNDLES = {
    "Buss Driver": "Buss Driver/MB_Buss Driver(LYX mod) - Routing Utility GUI Manager Tool - Batch add or remove sends or receives on selected tracks.lua",
    "Realive": "Realive/Lyx_Realive.lua",  # temporary: laptop testing via ReaPack sync
    "Lyx FX Router": "Lyx FX Router/Lyx_FX Router.lua",
    "Lyx MPElodyne": "Lyx MPElodyne/Lyx_MPElodyne.lua",
    "Lyx Tuner": "Lyx Tuner/Lyx_Tuner.lua",
    "Project Slimmer": "Project Slimmer/Lyx_Project slimmer.lua",
    "Theme Layout Modifier": "Theme Layout Modifier/Lyx_Theme Layout Modifier.lua",
    "neutronic_Quick Adder (Lyx mod)": "neutronic_Quick Adder (Lyx mod)/neutronic_Quick Adder 2.lua",
}
BUNDLE_SKIP = re.compile(r"(^|/)(test|_backup)/|_test\.lua$|handoff\.md$")

cats = {}
bundles = []
for folder, main_file in sorted(BUNDLES.items()):
    parts = [f for f in files if f.startswith(folder + "/") and not BUNDLE_SKIP.search(f)
             and modes.get(f) in ("100644", "100755")]
    if main_file not in parts: continue
    h, t = git("log", "-1", "--format=%H %cI", "--", *parts).split()
    ts = datetime.fromisoformat(t).astimezone(timezone.utc)
    bundles.append((main_file, sorted(parts), h, ts))
cats["Main"] = []
# files shipped inside the _Lyx_HOME package: bundled third-party scripts (MIT) + the macOS input dialog
EXTRA = {"_lib/_Lyx_HOME.lua": [f for f in files if f.startswith("_lib/deps/") and f.endswith(".lua")]
                                + [f for f in files if f == "_lib/lyx_input_dialog.js"]}  # macOS input dialog

for f in files:
    p = pick(f)
    if not p: continue
    cat, main = p
    h, t = git("log", "-1", "--format=%H %cI", "--", f, *EXTRA.get(f, [])).split()
    ts = datetime.fromisoformat(t).astimezone(timezone.utc)
    cats.setdefault(cat, []).append((f, main, h, ts))

out = ['<?xml version="1.0" encoding="utf-8"?>', '<index version="1" name="Lyx Scripts">', "  <metadata>",
       f'    <link rel="website">{WEBSITE}</link>', f"    <description><![CDATA[{ABOUT}]]></description>"]
if DONATE: out.insert(4, f'    <link rel="donation" href="{escape(DONATE)}">Donate</link>')
out.append("  </metadata>")
for cat in sorted(cats):
    out.append(f"  <category name={quoteattr(cat)}>")
    for f, main, h, ts in sorted(cats[cat]):
        name = f.rsplit("/", 1)[-1]
        url = f"https://github.com/{REPO}/raw/{h}/{quote(f)}"
        m = f" main={quoteattr(main)}" if main else ""
        if cat == "Main": m += f" file={quoteattr('../' + f)}"  # Scripts/Lyx Scripts/<name> or _lib/<name>
        elif name in OLD_NAME: m += f" file={quoteattr(name)}"  # package keeps the old name, file gets the new one
        out.append(f"    <reapack name={quoteattr(OLD_NAME.get(name, name))} type=\"script\" desc={quoteattr(name[:-4])}>")
        out.append(f"      <version name=\"{ts:%Y.%m.%d.%H%M}\" author=\"Lyx\" time=\"{ts:%Y-%m-%dT%H:%M:%SZ}\">")
        out += changelog(f, h)
        out.append(f"        <source{m}>{escape(url)}</source>")
        for x in EXTRA.get(f, []):
            out.append(f"        <source file={quoteattr('../' + x)}>{escape(f'https://github.com/{REPO}/raw/{h}/{quote(x)}')}</source>")
        out.append("      </version>")
        out.append("    </reapack>")
    if cat == "Main":
        for main_file, parts, h, ts in bundles:
            name = main_file.rsplit("/", 1)[-1]
            out.append(f"    <reapack name={quoteattr(name)} type=\"script\" desc={quoteattr(name[:-4])}>")
            out.append(f"      <version name=\"{ts:%Y.%m.%d.%H%M}\" author=\"Lyx\" time=\"{ts:%Y-%m-%dT%H:%M:%SZ}\">")
            out += changelog(main_file, h)
            for f in parts:
                url = f"https://github.com/{REPO}/raw/{h}/{quote(f)}"
                m = ' main="main"' if f == main_file else ""
                out.append(f"        <source{m} file={quoteattr('../' + f)}>{escape(url)}</source>")
            out.append("      </version>")
            out.append("    </reapack>")
    out.append("  </category>")
out.append("</index>")
open("index.xml", "w", encoding="utf-8").write("\n".join(out) + "\n")
print({c: len(v) for c, v in cats.items()}, "bundles:", [b[0].split("/")[0] for b in bundles], file=sys.stderr)
