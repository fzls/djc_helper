#!/usr/bin/env python3
"""向 Flutter iOS 工程注入 DjcRunWidget Widget Extension target（幂等）。

用途：灵动岛 Live Activity 的 UI 必须在 Widget Extension（appex）内实现，
Flutter 模板工程没有该 target，脚本向 project.pbxproj 补齐：
- DjcRunWidget app-extension target（SwiftUI + WidgetKit + ActivityKit）
- 共享的 DjcRunAttributes.swift 同时编入 Runner 与 Extension
- Runner 增加 Embed App Extensions phase 与 target 依赖

重复运行安全：检测到 DjcRunWidget 已存在时直接退出。
"""

from __future__ import annotations

import sys
from pathlib import Path

PBXPROJ = Path(__file__).resolve().parent.parent / "flutter" / "ios" / "Runner.xcodeproj" / "project.pbxproj"

# 24 位十六进制 ID（D9C0 前缀避免与 Flutter 模板冲突）
ID_APP_EX = "D9C0A0A00000000000000001"  # FileReference DjcRunWidget.appex
ID_SW_BUNDLE = "D9C0A0A00000000000000002"  # FileReference DjcRunWidgetBundle.swift
ID_SW_UI = "D9C0A0A00000000000000003"  # FileReference DjcRunLiveActivity.swift
ID_SW_ATTRS = "D9C0A0A00000000000000004"  # FileReference DjcRunAttributes.swift
ID_PLIST = "D9C0A0A00000000000000005"  # FileReference Extension Info.plist
ID_SW_MANAGER = "D9C0A0A00000000000000006"  # FileReference Runner/DjcLiveActivityManager.swift
ID_BF_BUNDLE = "D9C0B0B00000000000000001"  # bundle.swift in Extension Sources
ID_BF_UI = "D9C0B0B00000000000000002"  # ui.swift in Extension Sources
ID_BF_ATTRS_EXT = "D9C0B0B00000000000000003"  # attrs.swift in Extension Sources
ID_BF_ATTRS_RUNNER = "D9C0B0B00000000000000004"  # attrs.swift in Runner Sources
ID_BF_APP_EX = "D9C0B0B00000000000000005"  # appex in Embed App Extensions
ID_BF_MANAGER = "D9C0B0B00000000000000006"  # manager.swift in Runner Sources
ID_PHASE_SOURCES = "D9C0C0C00000000000000001"
ID_PHASE_FRAMEWORKS = "D9C0C0C00000000000000002"
ID_PHASE_RESOURCES = "D9C0C0C00000000000000003"
ID_PHASE_EMBED = "D9C0C0C00000000000000004"
ID_GROUP_WIDGET = "D9C0D0D00000000000000001"
ID_TARGET = "D9C0E0E00000000000000001"
ID_PROXY = "D9C0F0F00000000000000001"
ID_DEPENDENCY = "D9C0F0F00000000000000002"
ID_CONFIG_DEBUG = "D9C010100000000000000001"
ID_CONFIG_RELEASE = "D9C010100000000000000002"
ID_CONFIG_LIST = "D9C020200000000000000001"

BUNDLE_ID = "com.djchelper.djcHelperMobile.DjcRunWidget"


def inject(text: str) -> str:
    if "DjcRunWidget" in text:
        print("DjcRunWidget target already present, skip")
        return text

    def must_replace(s: str, old: str, new: str, label: str) -> str:
        assert old in s, f"anchor not found: {label}"
        assert s.count(old) == 1, f"anchor not unique: {label} ({s.count(old)})"
        return s.replace(old, new, 1)

    # 1) PBXBuildFile
    anchor = "/* Begin PBXBuildFile section */\n"
    build_files = f"""{anchor}\t\t{ID_BF_BUNDLE} /* DjcRunWidgetBundle.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_SW_BUNDLE} /* DjcRunWidgetBundle.swift */; }};
\t\t{ID_BF_UI} /* DjcRunLiveActivity.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_SW_UI} /* DjcRunLiveActivity.swift */; }};
\t\t{ID_BF_ATTRS_EXT} /* DjcRunAttributes.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_SW_ATTRS} /* DjcRunAttributes.swift */; }};
\t\t{ID_BF_ATTRS_RUNNER} /* DjcRunAttributes.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_SW_ATTRS} /* DjcRunAttributes.swift */; }};
\t\t{ID_BF_APP_EX} /* DjcRunWidget.appex in Embed App Extensions */ = {{isa = PBXBuildFile; fileRef = {ID_APP_EX} /* DjcRunWidget.appex */; settings = {{attributes = (RemoveHeadersOnCopy, ); }}; }};
\t\t{ID_BF_MANAGER} /* DjcLiveActivityManager.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {ID_SW_MANAGER} /* DjcLiveActivityManager.swift */; }};
"""
    text = must_replace(text, anchor, build_files, "PBXBuildFile begin")

    # 2) PBXContainerItemProxy
    anchor = "/* Begin PBXContainerItemProxy section */\n"
    proxy = f"""{anchor}\t\t{ID_PROXY} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = 97C146E61CF9000F007C117D /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {ID_TARGET};
\t\t\tremoteInfo = DjcRunWidget;
\t\t}};
"""
    text = must_replace(text, anchor, proxy, "PBXContainerItemProxy begin")

    # 3) PBXCopyFilesBuildPhase（Embed App Extensions）
    anchor = "/* End PBXCopyFilesBuildPhase section */\n"
    embed = f"""\t\t{ID_PHASE_EMBED} /* Embed App Extensions */ = {{
\t\t\tisa = PBXCopyFilesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tdstPath = "";
\t\t\tdstSubfolderSpec = 13;
\t\t\tfiles = (
\t\t\t\t{ID_BF_APP_EX} /* DjcRunWidget.appex in Embed App Extensions */,
\t\t\t);
\t\t\tname = "Embed App Extensions";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
"""
    text = must_replace(text, anchor, embed + anchor, "PBXCopyFilesBuildPhase end")

    # 4) PBXFileReference
    anchor = "/* Begin PBXFileReference section */\n"
    filerefs = f"""{anchor}\t\t{ID_APP_EX} /* DjcRunWidget.appex */ = {{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; includeInIndex = 0; path = DjcRunWidget.appex; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{ID_SW_BUNDLE} /* DjcRunWidgetBundle.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DjcRunWidgetBundle.swift; sourceTree = "<group>"; }};
\t\t{ID_SW_UI} /* DjcRunLiveActivity.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DjcRunLiveActivity.swift; sourceTree = "<group>"; }};
\t\t{ID_SW_ATTRS} /* DjcRunAttributes.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DjcRunAttributes.swift; sourceTree = "<group>"; }};
\t\t{ID_PLIST} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; }};
\t\t{ID_SW_MANAGER} /* DjcLiveActivityManager.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = DjcLiveActivityManager.swift; sourceTree = "<group>"; }};
"""
    text = must_replace(text, anchor, filerefs, "PBXFileReference begin")

    # 5) PBXFrameworksBuildPhase
    anchor = "/* Begin PBXFrameworksBuildPhase section */\n"
    frameworks = f"""{anchor}\t\t{ID_PHASE_FRAMEWORKS} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
"""
    text = must_replace(text, anchor, frameworks, "PBXFrameworksBuildPhase begin")

    # 6) PBXGroup：主组加 widget group；Products 组加 appex；新 widget group
    text = must_replace(
        text,
        '\t\t\t\t331C8082294A63A400263BE5 /* RunnerTests */,\n\t\t\t);\n\t\t\tsourceTree = "<group>";',
        "\t\t\t\t331C8082294A63A400263BE5 /* RunnerTests */,\n\t\t\t\t"
        + ID_GROUP_WIDGET
        + ' /* DjcRunWidget */,\n\t\t\t);\n\t\t\tsourceTree = "<group>";',
        "main group children",
    )
    text = must_replace(
        text,
        "\t\t\t\t331C8081294A63A400263BE5 /* RunnerTests.xctest */,\n",
        "\t\t\t\t331C8081294A63A400263BE5 /* RunnerTests.xctest */,\n\t\t\t\t"
        + ID_APP_EX
        + " /* DjcRunWidget.appex */,\n",
        "products group children",
    )
    anchor = "/* End PBXGroup section */\n"
    group = f"""\t\t{ID_GROUP_WIDGET} /* DjcRunWidget */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{ID_SW_BUNDLE} /* DjcRunWidgetBundle.swift */,
\t\t\t\t{ID_SW_UI} /* DjcRunLiveActivity.swift */,
\t\t\t\t{ID_SW_ATTRS} /* DjcRunAttributes.swift */,
\t\t\t\t{ID_PLIST} /* Info.plist */,
\t\t\t);
\t\t\tpath = DjcRunWidget;
\t\t\tsourceTree = "<group>";
\t\t}};
"""
    text = must_replace(text, anchor, group + anchor, "PBXGroup end")

    # 7) PBXNativeTarget
    anchor = "/* End PBXNativeTarget section */\n"
    target = f"""\t\t{ID_TARGET} /* DjcRunWidget */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {ID_CONFIG_LIST} /* Build configuration list for PBXNativeTarget "DjcRunWidget" */;
\t\t\tbuildPhases = (
\t\t\t\t{ID_PHASE_SOURCES} /* Sources */,
\t\t\t\t{ID_PHASE_FRAMEWORKS} /* Frameworks */,
\t\t\t\t{ID_PHASE_RESOURCES} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = DjcRunWidget;
\t\t\tpackageProductDependencies = (
\t\t\t);
\t\t\tproductName = DjcRunWidget;
\t\t\tproductReference = {ID_APP_EX} /* DjcRunWidget.appex */;
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};
"""
    text = must_replace(text, anchor, target + anchor, "PBXNativeTarget end")

    # 8) PBXProject targets
    text = must_replace(
        text,
        "\t\t\t\t97C146ED1CF9000F007C117D /* Runner */,\n",
        "\t\t\t\t97C146ED1CF9000F007C117D /* Runner */,\n\t\t\t\t" + ID_TARGET + " /* DjcRunWidget */,\n",
        "project targets list",
    )

    # 9) PBXResourcesBuildPhase
    anchor = "/* Begin PBXResourcesBuildPhase section */\n"
    resources = f"""{anchor}\t\t{ID_PHASE_RESOURCES} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
"""
    text = must_replace(text, anchor, resources, "PBXResourcesBuildPhase begin")

    # 10) PBXSourcesBuildPhase：新增 Extension Sources；Runner Sources 加共享 attrs
    anchor = "/* Begin PBXSourcesBuildPhase section */\n"
    sources = f"""{anchor}\t\t{ID_PHASE_SOURCES} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t\t{ID_BF_BUNDLE} /* DjcRunWidgetBundle.swift in Sources */,
\t\t\t\t{ID_BF_UI} /* DjcRunLiveActivity.swift in Sources */,
\t\t\t\t{ID_BF_ATTRS_EXT} /* DjcRunAttributes.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
"""
    text = must_replace(text, anchor, sources, "PBXSourcesBuildPhase begin")
    text = must_replace(
        text,
        "\t\t\t\t74858FAF1ED2DC5600515810 /* AppDelegate.swift in Sources */,\n",
        "\t\t\t\t74858FAF1ED2DC5600515810 /* AppDelegate.swift in Sources */,\n\t\t\t\t"
        + ID_BF_ATTRS_RUNNER
        + " /* DjcRunAttributes.swift in Sources */,\n",
        "Runner Sources files",
    )

    # 10b) Runner：group children 挂 manager fileRef、Sources 编入 manager（Live Activity 管理器属 Runner）
    text = must_replace(
        text,
        "\t\t\t\t74858FAE1ED2DC5600515810 /* AppDelegate.swift */,\n",
        "\t\t\t\t74858FAE1ED2DC5600515810 /* AppDelegate.swift */,\n\t\t\t\t"
        + ID_SW_MANAGER
        + " /* DjcLiveActivityManager.swift */,\n",
        "Runner group children",
    )
    text = must_replace(
        text,
        "\t\t\t\t74858FAF1ED2DC5600515810 /* AppDelegate.swift in Sources */,\n",
        "\t\t\t\t74858FAF1ED2DC5600515810 /* AppDelegate.swift in Sources */,\n\t\t\t\t"
        + ID_BF_MANAGER
        + " /* DjcLiveActivityManager.swift in Sources */,\n",
        "Runner Sources manager",
    )

    # 11) PBXTargetDependency
    anchor = "/* Begin PBXTargetDependency section */\n"
    dependency = f"""{anchor}\t\t{ID_DEPENDENCY} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {ID_TARGET} /* DjcRunWidget */;
\t\t\ttargetProxy = {ID_PROXY} /* PBXContainerItemProxy */;
\t\t}};
"""
    text = must_replace(text, anchor, dependency, "PBXTargetDependency begin")

    # 12) Runner target：buildPhases 加 embed、dependencies 加依赖、weak link ActivityKit
    text = must_replace(
        text,
        "\t\t\t\t9705A1C41CF9048500538489 /* Embed Frameworks */,\n",
        "\t\t\t\t9705A1C41CF9048500538489 /* Embed Frameworks */,\n\t\t\t\t"
        + ID_PHASE_EMBED
        + " /* Embed App Extensions */,\n",
        "Runner buildPhases",
    )
    text = must_replace(
        text,
        "\t\t\tdependencies = (\n\t\t\t);\n\t\t\tname = Runner;",
        "\t\t\tdependencies = (\n\t\t\t\t"
        + ID_DEPENDENCY
        + " /* PBXTargetDependency */,\n\t\t\t);\n\t\t\tname = Runner;",
        "Runner dependencies",
    )
    # Runner 三个 config（Debug/Release/Profile）加 ActivityKit weak link（deployment target 15.0）
    ldflags = (
        '\t\t\t\tOTHER_LDFLAGS = (\n\t\t\t\t\t"$(inherited)",\n'
        '\t\t\t\t\t"-weak_framework",\n\t\t\t\t\tActivityKit,\n\t\t\t\t);\n'
    )
    runner_configs = [
        "97C147061CF9000F007C117D /* Debug */",
        "97C147071CF9000F007C117D /* Release */",
        "249021D4217E4FDB00AE95B9 /* Profile */",
    ]
    for cfg in runner_configs:
        start = text.find(f"\t\t{cfg} = {{")
        assert start != -1, f"runner config not found: {cfg}"
        end = text.find("\t\t};", start)
        seg = text[start:end]
        assert 'SWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";' in seg, cfg
        seg2 = seg.replace(
            '\t\t\t\tSWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";\n',
            '\t\t\t\tSWIFT_OBJC_BRIDGING_HEADER = "Runner/Runner-Bridging-Header.h";\n' + ldflags,
            1,
        )
        text = text[:start] + seg2 + text[end:]

    # 13) XCBuildConfiguration（Extension Debug/Release）
    anchor = "/* End XCBuildConfiguration section */\n"

    def config(name: str, cfg_id: str, base_ref: str, extra: str) -> str:
        return f"""\t\t{cfg_id} /* {name} */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {base_ref};
\t\t\tbuildSettings = {{
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = "$(FLUTTER_BUILD_NUMBER)";
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = DjcRunWidget/Info.plist;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 16.1;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t\t"@executable_path/../../Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = "$(FLUTTER_BUILD_NAME)";
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_ID};
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t\tVERSIONING_SYSTEM = "apple-generic";
{extra}\t\t\t}};
\t\t\tname = {name};
\t\t}};
"""

    debug_cfg = config(
        "Debug",
        ID_CONFIG_DEBUG,
        "9740EEB21CF90195004384FC /* Debug.xcconfig */",
        '\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;\n\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";\n',
    )
    release_cfg = config(
        "Release",
        ID_CONFIG_RELEASE,
        "7AFA3C8E1D35360C0083082E /* Release.xcconfig */",
        "\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;\n",
    )
    text = must_replace(text, anchor, debug_cfg + release_cfg + anchor, "XCBuildConfiguration end")

    # 14) XCConfigurationList
    anchor = "/* End XCConfigurationList section */\n"
    config_list = f"""\t\t{ID_CONFIG_LIST} /* Build configuration list for PBXNativeTarget "DjcRunWidget" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{ID_CONFIG_DEBUG} /* Debug */,
\t\t\t\t{ID_CONFIG_RELEASE} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
"""
    text = must_replace(text, anchor, config_list + anchor, "XCConfigurationList end")

    return text


def main() -> int:
    raw = PBXPROJ.read_text(encoding="utf-8")
    updated = inject(raw)
    if updated == raw:
        return 0
    PBXPROJ.write_text(updated, encoding="utf-8", newline="\n")
    print(f"Injected DjcRunWidget target into {PBXPROJ}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
