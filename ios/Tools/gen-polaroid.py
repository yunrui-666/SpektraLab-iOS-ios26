#!/usr/bin/env python3
"""Regenerate ios/PolaroidLab.xcodeproj/project.pbxproj from the filesystem.

    python3 ios/Tools/gen-polaroid.py            # write
    python3 ios/Tools/gen-polaroid.py --check    # exit 1 if stale

Same idea as gen-project.py (which builds the One Photo project): the project
file is derived from what is on disk, object ids are a sha1 of a stable key,
and running it twice produces a byte-identical file. This target is only the
WebView shell (Swift + PNG icons, no engine, no C++), so it is a small,
self-contained generator.
"""

from __future__ import annotations

import hashlib
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]          # ios/
APP = "PolaroidLab"
PRODUCT_NAME = "PolaroidLab"
IOS_MIN = "17.0"
MARKETING_VERSION = "1.0.0"
BUILD_NUMBER = "1"
BUNDLE_ID = os.environ.get("POLAROID_BUNDLE_ID") or "com.onephoto.polaroid"


def uid(key: str) -> str:
    return hashlib.sha1(key.encode()).hexdigest()[:24].upper()


def file_type(p: Path) -> str:
    return {
        ".swift": "sourcecode.swift",
        ".plist": "text.plist.xml",
        ".png": "image.png",
    }.get(p.suffix, "file")


def app_files() -> list[Path]:
    src = ROOT / APP
    files = []
    for p in sorted(src.rglob("*")):
        if not p.is_file():
            continue
        if p.name.startswith("."):
            continue
        if p.suffix in (".swift", ".png"):
            files.append(p)
    return files


class Project:
    def __init__(self) -> None:
        self.objects: list[str] = []

    def add(self, id_: str, body: str, comment: str = "") -> None:
        c = f" /* {comment} */" if comment else ""
        self.objects.append(f"\t\t{id_}{c} = {body};")


def build() -> str:
    p = Project()
    files = app_files()
    rel = lambda path: path.relative_to(ROOT).as_posix()
    group_rel = lambda path: path.relative_to(ROOT / APP).as_posix()

    # --- file references, grouped by their directory under PolaroidLab/
    dirs: dict[Path, list[Path]] = {}
    for f in files:
        dirs.setdefault(f.parent, []).append(f)

    group_ids: list[tuple[str, str]] = []
    file_refs: dict[Path, str] = {}
    for directory in sorted(dirs):
        children = []
        for f in sorted(dirs[directory], key=lambda q: q.name.lower()):
            fid = uid("file:" + rel(f))
            file_refs[f] = fid
            p.add(fid,
                  f'{{isa = PBXFileReference; lastKnownFileType = {file_type(f)}; '
                  f'path = "{f.name}"; sourceTree = "<group>"; }}', f.name)
            children.append((fid, f.name))
        gid = uid("group:" + rel(directory))
        p.add(gid,
              '{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n'
              + ",\n".join(f"\t\t\t\t{cid} /* {cname} */" for cid, cname in children)
              + f'\n\t\t\t);\n\t\t\tpath = "{directory.name}";\n\t\t\tsourceTree = "<group>";\n\t\t}}',
              directory.name)
        group_ids.append((gid, directory.name))

    # nested? the app has a single flat source directory (PolaroidLab/).
    app_group = group_ids[0][0] if group_ids else uid("group:empty")

    app_product = uid("product:app")
    p.add(app_product,
          f'{{isa = PBXFileReference; explicitFileType = wrapper.application; '
          f'includeInIndex = 0; path = {PRODUCT_NAME}.app; sourceTree = BUILT_PRODUCTS_DIR; }}',
          f"{PRODUCT_NAME}.app")
    products = uid("group:products")
    p.add(products,
          '{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n'
          f'\t\t\t\t{app_product} /* {PRODUCT_NAME}.app */\n'
          '\t\t\t);\n\t\t\tname = Products;\n\t\t\tsourceTree = "<group>";\n\t\t}',
          "Products")
    main_group = uid("group:main")
    p.add(main_group,
          '{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n'
          f'\t\t\t\t{app_group} /* {APP} */,\n'
          f'\t\t\t\t{products} /* Products */\n'
          '\t\t\t);\n\t\t\tsourceTree = "<group>";\n\t\t}', "Main")

    def phase(kind: str, pred, tag: str) -> str:
        ids = []
        for f in files:
            if not pred(f):
                continue
            fid = file_refs[f]
            bid = uid(f"build:{tag}:{rel(f)}")
            p.add(bid, f"{{isa = PBXBuildFile; fileRef = {fid}; }}", f.name)
            ids.append(f"\t\t\t\t{bid} /* {f.name} */")
        pid = uid(f"phase:{tag}:{kind}")
        p.add(pid,
              f'{{\n\t\t\tisa = {kind};\n\t\t\tbuildActionMask = 2147483647;\n'
              f'\t\t\tfiles = (\n' + ",\n".join(ids) + "\n\t\t\t);\n"
              f'\t\t\trunOnlyForDeploymentPostprocessing = 0;\n\t\t}}', tag)
        return pid

    sources = phase("PBXSourcesBuildPhase", lambda q: q.suffix == ".swift", "sources")
    frameworks = phase("PBXFrameworksBuildPhase", lambda q: False, "frameworks")
    resources = phase("PBXResourcesBuildPhase", lambda q: q.suffix == ".png", "resources")

    def cfg(tag: str, name: str, settings: dict, extra: dict) -> str:
        cid = uid(f"cfg:{tag}:{name}")
        merged = {**settings, **extra}
        body = "\n".join(f"\t\t\t\t{k} = {v};" for k, v in sorted(merged.items()))
        p.add(cid,
              f'{{\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {{\n{body}\n'
              f'\t\t\t}};\n\t\t\tname = {name};\n\t\t}}', name)
        return cid

    target_settings = {
        "SWIFT_VERSION": "6.0",
        "SWIFT_STRICT_CONCURRENCY": "complete",
        "IPHONEOS_DEPLOYMENT_TARGET": IOS_MIN,
        "SDKROOT": "iphoneos",
        "TARGETED_DEVICE_FAMILY": '"1"',
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": '""',
        "DEVELOPMENT_TEAM": '""',
        "PRODUCT_NAME": PRODUCT_NAME,
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_ID,
        "INFOPLIST_FILE": f"{APP}/Info.plist",
        "GENERATE_INFOPLIST_FILE": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "MARKETING_VERSION": MARKETING_VERSION,
        "CURRENT_PROJECT_VERSION": BUILD_NUMBER,
        "SWIFT_EMIT_LOC_STRINGS": "NO",
        "ENABLE_BITCODE": "NO",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        "LD_RUNPATH_SEARCH_PATHS": '"$(inherited) @executable_path/Frameworks"',
        "SUPPORTS_MACCATALYST": "NO",
        "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
        "INFOPLIST_ENABLE_CFBUNDLEICONS_MERGE": "NO",
        "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
    }
    debug_extra = {
        "SWIFT_OPTIMIZATION_LEVEL": '"-Onone"',
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "ENABLE_TESTABILITY": "YES",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG",
        "ONLY_ACTIVE_ARCH": "YES",
    }
    release_extra = {
        "SWIFT_OPTIMIZATION_LEVEL": '"-O"',
        "DEBUG_INFORMATION_FORMAT": '"dwarf-with-dsym"',
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "ONLY_ACTIVE_ARCH": "NO",
    }
    d = cfg("target", "Debug", target_settings, debug_extra)
    r = cfg("target", "Release", target_settings, release_extra)
    target_list = uid("cfglist:target")
    p.add(target_list,
          '{\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n'
          f'\t\t\t\t{d} /* Debug */,\n\t\t\t\t{r} /* Release */\n'
          '\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n'
          '\t\t\tdefaultConfigurationName = Release;\n\t\t}', "Target configuration list")

    project_settings = {
        "SWIFT_VERSION": "6.0",
        "IPHONEOS_DEPLOYMENT_TARGET": IOS_MIN,
        "SDKROOT": "iphoneos",
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "GCC_NO_COMMON_BLOCKS": "YES",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
        "ONLY_ACTIVE_ARCH": "YES",
    }
    pd = cfg("project", "Debug", project_settings, {})
    pr = cfg("project", "Release", project_settings, {})
    project_list = uid("cfglist:project")
    p.add(project_list,
          '{\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n'
          f'\t\t\t\t{pd} /* Debug */,\n\t\t\t\t{pr} /* Release */\n'
          '\t\t\t);\n\t\t\tdefaultConfigurationIsVisible = 0;\n'
          '\t\t\tdefaultConfigurationName = Release;\n\t\t}', "Project configuration list")

    app_target = uid("target:app")
    p.add(app_target,
          '{\n\t\t\tisa = PBXNativeTarget;\n'
          f'\t\t\tbuildConfigurationList = {target_list};\n'
          '\t\t\tbuildPhases = (\n'
          f'\t\t\t\t{sources} /* Sources */,\n'
          f'\t\t\t\t{frameworks} /* Frameworks */,\n'
          f'\t\t\t\t{resources} /* Resources */\n'
          '\t\t\t);\n\t\t\tbuildRules = (\n\t\t\t);\n\t\t\tdependencies = (\n\t\t\t);\n'
          f'\t\t\tname = {APP};\n\t\t\tproductName = {APP};\n'
          f'\t\t\tproductReference = {app_product} /* {PRODUCT_NAME}.app */;\n'
          '\t\t\tproductType = "com.apple.product-type.application";\n\t\t}', APP)

    project = uid("project")
    p.add(project,
          '{\n\t\t\tisa = PBXProject;\n'
          '\t\t\tattributes = {\n\t\t\t\tBuildIndependentTargetsInParallel = 1;\n'
          '\t\t\t\tLastSwiftUpdateCheck = 1600;\n\t\t\t\tLastUpgradeCheck = 1600;\n\t\t\t};\n'
          f'\t\t\tbuildConfigurationList = {project_list};\n'
          '\t\t\tcompatibilityVersion = "Xcode 14.0";\n\t\t\tdevelopmentRegion = en;\n'
          '\t\t\thasScannedForEncodings = 0;\n\t\t\tknownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase\n\t\t\t);\n'
          f'\t\t\tmainGroup = {main_group};\n\t\t\tproductRefGroup = {products};\n'
          '\t\t\tprojectDirPath = "";\n\t\t\tprojectRoot = "";\n'
          f'\t\t\ttargets = (\n\t\t\t\t{app_target} /* {APP} */\n\t\t\t);\n\t\t}}', "Project object")

    body = "\n".join(p.objects)
    return ("// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {\n\t};\n"
            "\tobjectVersion = 56;\n\tobjects = {\n" + body + "\n\t};\n"
            f"\trootObject = {project} /* Project object */;\n}}\n")


def scheme() -> str:
    target = uid("target:app")
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target}"
               BuildableName = "{APP}.app"
               BlueprintName = "{APP}"
               ReferencedContainer = "container:{APP}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target}"
            BuildableName = "{APP}.app"
            BlueprintName = "{APP}"
            ReferencedContainer = "container:{APP}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target}"
            BuildableName = "{APP}.app"
            BlueprintName = "{APP}"
            ReferencedContainer = "container:{APP}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug"></AnalyzeAction>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"></ArchiveAction>
</Scheme>
"""


def write_bundle_id() -> None:
    path = ROOT / APP / "Info.plist"
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(r"(<key>CFBundleIdentifier</key>\s*<string>)[^<]*(</string>)")
    replaced, hits = pattern.subn(lambda m: m.group(1) + BUNDLE_ID + m.group(2), text)
    assert hits == 1, f"expected one CFBundleIdentifier in {path}, found {hits}"
    if replaced != text:
        path.write_text(replaced, encoding="utf-8")
        print(f"wrote {path} (CFBundleIdentifier = {BUNDLE_ID})")


def main() -> None:
    out = ROOT / f"{APP}.xcodeproj" / "project.pbxproj"
    text = build()
    scheme_text = scheme()
    scheme_dir = ROOT / f"{APP}.xcodeproj" / "xcshareddata" / "xcschemes"
    scheme_path = scheme_dir / f"{APP}.xcscheme"

    if "--check" in sys.argv:
        stale = False
        if not out.exists() or out.read_text(encoding="utf-8") != text:
            print("project.pbxproj is stale; run ios/Tools/gen-polaroid.py")
            stale = True
        if not scheme_path.exists() or scheme_path.read_text(encoding="utf-8") != scheme_text:
            print("PolaroidLab.xcscheme is stale; run ios/Tools/gen-polaroid.py")
            stale = True
        if stale:
            sys.exit(1)
        print("PolaroidLab project is current")
        return

    write_bundle_id()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text, encoding="utf-8")
    print(f"wrote {out}")
    scheme_dir.mkdir(parents=True, exist_ok=True)
    scheme_path.write_text(scheme_text, encoding="utf-8")
    print(f"wrote {scheme_path}")


if __name__ == "__main__":
    main()
