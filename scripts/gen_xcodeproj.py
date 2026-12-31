# -*- coding: utf-8 -*-
"""Генерирует TonMusic.xcodeproj/project.pbxproj из списка файлов (без XcodeGen).

Запуск: python scripts/gen_xcodeproj.py  (из корня music-app-ios)
"""
import hashlib
import io
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJECT_NAME = "TonMusic"
BUNDLE_ID = "app.ton.player"

SWIFT_FILES = sorted(
    f for f in os.listdir(os.path.join(ROOT, "TonMusic", "Sources")) if f.endswith(".swift")
)


def uid(key):
    return hashlib.md5(key.encode("utf-8")).hexdigest()[:24].upper()


def q(s):
    if s and all(c.isalnum() or c in "._/$()" for c in s):
        return s
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


lines = []
A = lines.append

A("// !$*UTF8*$!")
A("{")
A("\tarchiveVersion = 1;")
A("\tclasses = {")
A("\t};")
A("\tobjectVersion = 56;")
A("\tobjects = {")
A("")

# ---------- PBXBuildFile ----------
A("/* Begin PBXBuildFile section */")
build_ids = {}
for f in SWIFT_FILES:
    bid = uid("build:" + f)
    build_ids[f] = bid
    A("\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };" % (bid, f, uid("file:" + f), f))
web_build = uid("build:WebAssets")
A("\t\t%s /* WebAssets in Resources */ = {isa = PBXBuildFile; fileRef = %s /* WebAssets */; };" % (web_build, uid("file:WebAssets")))
lib_build = uid("build:libsqlite3")
A("\t\t%s /* libsqlite3.tbd in Frameworks */ = {isa = PBXBuildFile; fileRef = %s /* libsqlite3.tbd */; };" % (lib_build, uid("file:libsqlite3")))
A("/* End PBXBuildFile section */")
A("")

# ---------- PBXFileReference ----------
A("/* Begin PBXFileReference section */")
for f in SWIFT_FILES:
    A('\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = %s; sourceTree = "<group>"; };' % (uid("file:" + f), f, q(f)))
A('\t\t%s /* WebAssets */ = {isa = PBXFileReference; lastKnownFileType = folder; path = TonMusic/WebAssets; sourceTree = "<group>"; };' % uid("file:WebAssets"))
A('\t\t%s /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = TonMusic/Info.plist; sourceTree = "<group>"; };' % uid("file:Info.plist"))
A('\t\t%s /* libsqlite3.tbd */ = {isa = PBXFileReference; lastKnownFileType = "sourcecode.text-based-dylib"; name = libsqlite3.tbd; path = usr/lib/libsqlite3.tbd; sourceTree = SDKROOT; };' % uid("file:libsqlite3"))
A('\t\t%s /* %s.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = %s.app; sourceTree = BUILT_PRODUCTS_DIR; };' % (uid("product"), PROJECT_NAME, PROJECT_NAME))
A("/* End PBXFileReference section */")
A("")

# ---------- PBXFrameworksBuildPhase ----------
A("/* Begin PBXFrameworksBuildPhase section */")
fw_phase = uid("phase:frameworks")
A("\t\t%s /* Frameworks */ = {" % fw_phase)
A("\t\t\tisa = PBXFrameworksBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
A("\t\t\t\t%s /* libsqlite3.tbd in Frameworks */," % lib_build)
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXFrameworksBuildPhase section */")
A("")

# ---------- PBXGroup ----------
main_group = uid("group:main")
sources_group = uid("group:sources")
frameworks_group = uid("group:frameworks")
products_group = uid("group:products")
A("/* Begin PBXGroup section */")
A("\t\t%s = {" % main_group)
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
A("\t\t\t\t%s /* Sources */," % sources_group)
A("\t\t\t\t%s /* WebAssets */," % uid("file:WebAssets"))
A("\t\t\t\t%s /* Info.plist */," % uid("file:Info.plist"))
A("\t\t\t\t%s /* Frameworks */," % frameworks_group)
A("\t\t\t\t%s /* Products */," % products_group)
A("\t\t\t);")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t%s /* Sources */ = {" % sources_group)
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
for f in SWIFT_FILES:
    A("\t\t\t\t%s /* %s */," % (uid("file:" + f), f))
A("\t\t\t);")
A("\t\t\tpath = TonMusic/Sources;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t%s /* Frameworks */ = {" % frameworks_group)
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
A("\t\t\t\t%s /* libsqlite3.tbd */," % uid("file:libsqlite3"))
A("\t\t\t);")
A("\t\t\tname = Frameworks;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("\t\t%s /* Products */ = {" % products_group)
A("\t\t\tisa = PBXGroup;")
A("\t\t\tchildren = (")
A("\t\t\t\t%s /* %s.app */," % (uid("product"), PROJECT_NAME))
A("\t\t\t);")
A("\t\t\tname = Products;")
A("\t\t\tsourceTree = \"<group>\";")
A("\t\t};")
A("/* End PBXGroup section */")
A("")

# ---------- PBXNativeTarget ----------
target_id = uid("target")
sources_phase = uid("phase:sources")
resources_phase = uid("phase:resources")
A("/* Begin PBXNativeTarget section */")
A("\t\t%s /* %s */ = {" % (target_id, PROJECT_NAME))
A("\t\t\tisa = PBXNativeTarget;")
A("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXNativeTarget \"%s\" */;" % (uid("cfglist:target"), PROJECT_NAME))
A("\t\t\tbuildPhases = (")
A("\t\t\t\t%s /* Sources */," % sources_phase)
A("\t\t\t\t%s /* Frameworks */," % fw_phase)
A("\t\t\t\t%s /* Resources */," % resources_phase)
A("\t\t\t);")
A("\t\t\tbuildRules = (")
A("\t\t\t);")
A("\t\t\tdependencies = (")
A("\t\t\t);")
A("\t\t\tname = %s;" % PROJECT_NAME)
A("\t\t\tproductName = %s;" % PROJECT_NAME)
A("\t\t\tproductReference = %s /* %s.app */;" % (uid("product"), PROJECT_NAME))
A("\t\t\tproductType = \"com.apple.product-type.application\";")
A("\t\t};")
A("/* End PBXNativeTarget section */")
A("")

# ---------- PBXProject ----------
project_id = uid("project")
A("/* Begin PBXProject section */")
A("\t\t%s /* Project object */ = {" % project_id)
A("\t\t\tisa = PBXProject;")
A("\t\t\tattributes = {")
A("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
A("\t\t\t\tLastSwiftUpdateCheck = 1500;")
A("\t\t\t\tLastUpgradeCheck = 1500;")
A("\t\t\t\tTargetAttributes = {")
A("\t\t\t\t\t%s = {" % target_id)
A("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;")
A("\t\t\t\t\t};")
A("\t\t\t\t};")
A("\t\t\t};")
A("\t\t\tbuildConfigurationList = %s /* Build configuration list for PBXProject \"%s\" */;" % (uid("cfglist:project"), PROJECT_NAME))
A('\t\t\tcompatibilityVersion = "Xcode 14.0";')
A("\t\t\tdevelopmentRegion = ru;")
A("\t\t\thasScannedForEncodings = 0;")
A("\t\t\tknownRegions = (")
A("\t\t\t\tru,")
A("\t\t\t\ten,")
A("\t\t\t\tBase,")
A("\t\t\t);")
A("\t\t\tmainGroup = %s;" % main_group)
A("\t\t\tproductRefGroup = %s /* Products */;" % products_group)
A('\t\t\tprojectDirPath = "";')
A('\t\t\tprojectRoot = "";')
A("\t\t\ttargets = (")
A("\t\t\t\t%s /* %s */," % (target_id, PROJECT_NAME))
A("\t\t\t);")
A("\t\t};")
A("/* End PBXProject section */")
A("")

# ---------- PBXResourcesBuildPhase ----------
A("/* Begin PBXResourcesBuildPhase section */")
A("\t\t%s /* Resources */ = {" % resources_phase)
A("\t\t\tisa = PBXResourcesBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
A("\t\t\t\t%s /* WebAssets in Resources */," % web_build)
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXResourcesBuildPhase section */")
A("")

# ---------- PBXSourcesBuildPhase ----------
A("/* Begin PBXSourcesBuildPhase section */")
A("\t\t%s /* Sources */ = {" % sources_phase)
A("\t\t\tisa = PBXSourcesBuildPhase;")
A("\t\t\tbuildActionMask = 2147483647;")
A("\t\t\tfiles = (")
for f in SWIFT_FILES:
    A("\t\t\t\t%s /* %s in Sources */," % (build_ids[f], f))
A("\t\t\t);")
A("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
A("\t\t};")
A("/* End PBXSourcesBuildPhase section */")
A("")

# ---------- XCBuildConfiguration ----------
proj_debug = uid("cfg:project:debug")
proj_release = uid("cfg:project:release")
tgt_debug = uid("cfg:target:debug")
tgt_release = uid("cfg:target:release")

proj_common = [
    "ALWAYS_SEARCH_USER_PATHS = NO;",
    "CLANG_ENABLE_MODULES = YES;",
    "CLANG_ENABLE_OBJC_ARC = YES;",
    "CLANG_ENABLE_OBJC_WEAK = YES;",
    "COPY_PHASE_STRIP = NO;",
    "ENABLE_STRICT_OBJC_MSGSEND = YES;",
    "GCC_C_LANGUAGE_STANDARD = gnu11;",
    "GCC_NO_COMMON_BLOCKS = YES;",
    'IPHONEOS_DEPLOYMENT_TARGET = 15.0;',
    "SDKROOT = iphoneos;",
    "SWIFT_VERSION = 5.0;",
]
proj_debug_settings = proj_common + [
    "DEBUG_INFORMATION_FORMAT = dwarf;",
    "ENABLE_TESTABILITY = YES;",
    "GCC_DYNAMIC_NO_PIC = NO;",
    "GCC_OPTIMIZATION_LEVEL = 0;",
    'GCC_PREPROCESSOR_DEFINITIONS = (',
    '\t\t\t\t\t"DEBUG=1",',
    '\t\t\t\t\t"$(inherited)",',
    '\t\t\t\t);',
    "MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;",
    "ONLY_ACTIVE_ARCH = YES;",
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;',
    'SWIFT_OPTIMIZATION_LEVEL = "-Onone";',
]
proj_release_settings = proj_common + [
    "DEBUG_INFORMATION_FORMAT = \"dwarf-with-dsym\";",
    "ENABLE_NS_ASSERTIONS = NO;",
    "MTL_ENABLE_DEBUG_INFO = NO;",
    "SWIFT_COMPILATION_MODE = wholemodule;",
    'SWIFT_OPTIMIZATION_LEVEL = "-O";',
    "VALIDATE_PRODUCT = YES;",
]
target_settings = [
    "CODE_SIGN_STYLE = Automatic;",
    "CURRENT_PROJECT_VERSION = 1;",
    "GENERATE_INFOPLIST_FILE = NO;",
    "INFOPLIST_FILE = TonMusic/Info.plist;",
    "LD_RUNPATH_SEARCH_PATHS = (",
    '\t\t\t\t"$(inherited)",',
    '\t\t\t\t"@executable_path/Frameworks",',
    "\t\t\t);",
    "MARKETING_VERSION = 0.1.0;",
    "PRODUCT_BUNDLE_IDENTIFIER = %s;" % BUNDLE_ID,
    'PRODUCT_NAME = "$(TARGET_NAME)";',
    'SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";',
    "SWIFT_EMIT_LOC_STRINGS = NO;",
    'TARGETED_DEVICE_FAMILY = "1,2";',
]


def emit_cfg(cid, name, settings):
    A("\t\t%s /* %s */ = {" % (cid, name))
    A("\t\t\tisa = XCBuildConfiguration;")
    A("\t\t\tbuildSettings = {")
    for s in settings:
        for sub in s.split("\n"):
            A("\t\t\t\t" + sub)
    A("\t\t\t};")
    A("\t\t\tname = %s;" % name)
    A("\t\t};")


A("/* Begin XCBuildConfiguration section */")
emit_cfg(proj_debug, "Debug", proj_debug_settings)
emit_cfg(proj_release, "Release", proj_release_settings)
emit_cfg(tgt_debug, "Debug", target_settings)
emit_cfg(tgt_release, "Release", target_settings)
A("/* End XCBuildConfiguration section */")
A("")

# ---------- XCConfigurationList ----------
A("/* Begin XCConfigurationList section */")
for key, title in (("cfglist:project", 'Build configuration list for PBXProject "%s"' % PROJECT_NAME),
                   ("cfglist:target", 'Build configuration list for PBXNativeTarget "%s"' % PROJECT_NAME)):
    A("\t\t%s /* %s */ = {" % (uid(key), title))
    A("\t\t\tisa = XCConfigurationList;")
    A("\t\t\tbuildConfigurations = (")
    if key == "cfglist:project":
        A("\t\t\t\t%s /* Debug */," % proj_debug)
        A("\t\t\t\t%s /* Release */," % proj_release)
    else:
        A("\t\t\t\t%s /* Debug */," % tgt_debug)
        A("\t\t\t\t%s /* Release */," % tgt_release)
    A("\t\t\t);")
    A("\t\t\tdefaultConfigurationIsVisible = 0;")
    A("\t\t\tdefaultConfigurationName = Release;")
    A("\t\t};")
A("/* End XCConfigurationList section */")
A("\t};")
A("\trootObject = %s /* Project object */;" % project_id)
A("}")

proj_dir = os.path.join(ROOT, "%s.xcodeproj" % PROJECT_NAME)
os.makedirs(proj_dir, exist_ok=True)
with io.open(os.path.join(proj_dir, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(lines) + "\n")

# ---------- Shared scheme ----------
scheme_dir = os.path.join(proj_dir, "xcshareddata", "xcschemes")
os.makedirs(scheme_dir, exist_ok=True)
scheme = """<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{TARGET}"
               BuildableName = "{NAME}.app"
               BlueprintName = "{NAME}"
               ReferencedContainer = "container:{NAME}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{TARGET}"
            BuildableName = "{NAME}.app"
            BlueprintName = "{NAME}"
            ReferencedContainer = "container:{NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{TARGET}"
            BuildableName = "{NAME}.app"
            BlueprintName = "{NAME}"
            ReferencedContainer = "container:{NAME}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
""".replace("{TARGET}", target_id).replace("{NAME}", PROJECT_NAME)
with io.open(os.path.join(scheme_dir, "%s.xcscheme" % PROJECT_NAME), "w", encoding="utf-8", newline="\n") as f:
    f.write(scheme)

print("Generated", proj_dir, "with", len(SWIFT_FILES), "swift files")
