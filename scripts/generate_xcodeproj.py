#!/usr/bin/env python3
"""
Deterministic generator for Apple/OrcaWatch.xcodeproj (zero external dependencies).
Generates two native targets:
  1. OrcaCompanion (iOS 17+)
  2. OrcaWatch     (watchOS 10+, embedded inside OrcaCompanion.app/Watch/)
Both link the local Swift Package ../Packages/OrcaCore with zero paid entitlements.
"""

import hashlib
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APPLE_DIR = ROOT / "Apple"
PROJ_DIR = APPLE_DIR / "OrcaWatch.xcodeproj"


def oid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def collect_swift_files(target_dir: Path):
    return sorted(
        p.relative_to(APPLE_DIR).as_posix()
        for p in target_dir.rglob("*.swift")
    )


def generate():
    ios_swift = collect_swift_files(APPLE_DIR / "OrcaCompanion")
    watch_swift = collect_swift_files(APPLE_DIR / "OrcaWatch")

    # Core IDs
    PROJECT_ID = oid("project:OrcaWatch")
    MAIN_GROUP_ID = oid("group:main")
    PRODUCTS_GROUP_ID = oid("group:Products")
    IOS_GROUP_ID = oid("group:OrcaCompanion")
    WATCH_GROUP_ID = oid("group:OrcaWatch")
    CONFIG_REF_ID = oid("fileref:Config.xcconfig")

    PKG_REF_ID = oid("pkgref:../Packages/OrcaCore")
    IOS_PKG_PROD_ID = oid("pkgprod:ios:OrcaCore")
    WATCH_PKG_PROD_ID = oid("pkgprod:watch:OrcaCore")
    IOS_PKG_BF_ID = oid("bf:pkg:ios:OrcaCore")
    WATCH_PKG_BF_ID = oid("bf:pkg:watch:OrcaCore")

    IOS_TARGET_ID = oid("target:OrcaCompanion")
    WATCH_TARGET_ID = oid("target:OrcaWatch")
    IOS_PRODUCT_ID = oid("product:OrcaCompanion.app")
    WATCH_PRODUCT_ID = oid("product:OrcaWatch.app")

    WATCH_DEP_PROXY_ID = oid("proxy:OrcaWatch")
    WATCH_DEP_ID = oid("dep:OrcaWatch")
    EMBED_WATCH_BF_ID = oid("bf:embed:OrcaWatch.app")
    EMBED_WATCH_PHASE_ID = oid("phase:embed:OrcaWatch")

    IOS_SOURCES_PHASE_ID = oid("phase:sources:ios")
    IOS_FRAMEWORKS_PHASE_ID = oid("phase:frameworks:ios")
    IOS_RESOURCES_PHASE_ID = oid("phase:resources:ios")

    WATCH_SOURCES_PHASE_ID = oid("phase:sources:watch")
    WATCH_FRAMEWORKS_PHASE_ID = oid("phase:frameworks:watch")
    WATCH_RESOURCES_PHASE_ID = oid("phase:resources:watch")

    PROJ_CFG_LIST_ID = oid("cfglist:project")
    PROJ_DEBUG_ID = oid("cfg:project:Debug")
    PROJ_RELEASE_ID = oid("cfg:project:Release")

    IOS_CFG_LIST_ID = oid("cfglist:ios")
    IOS_DEBUG_ID = oid("cfg:ios:Debug")
    IOS_RELEASE_ID = oid("cfg:ios:Release")

    WATCH_CFG_LIST_ID = oid("cfglist:watch")
    WATCH_DEBUG_ID = oid("cfg:watch:Debug")
    WATCH_RELEASE_ID = oid("cfg:watch:Release")

    IOS_ASSETS_REF = oid("fileref:OrcaCompanion/Assets.xcassets")
    IOS_ASSETS_BF = oid("bf:res:OrcaCompanion/Assets.xcassets")
    IOS_PLIST_REF = oid("fileref:OrcaCompanion/Info.plist")

    WATCH_ASSETS_REF = oid("fileref:OrcaWatch/Assets.xcassets")
    WATCH_ASSETS_BF = oid("bf:res:OrcaWatch/Assets.xcassets")
    WATCH_PLIST_REF = oid("fileref:OrcaWatch/Info.plist")

    file_refs = []
    build_files = []
    ios_src_bfs = []
    watch_src_bfs = []
    ios_group_children = [IOS_PLIST_REF, IOS_ASSETS_REF]
    watch_group_children = [WATCH_PLIST_REF, WATCH_ASSETS_REF]

    for rel in ios_swift:
        fr = oid(f"fileref:{rel}")
        bf = oid(f"bf:src:{rel}")
        name = Path(rel).name
        file_refs.append(
            f'\t\t{fr} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};'
        )
        build_files.append(
            f'\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fr} /* {name} */; }};'
        )
        ios_src_bfs.append((bf, name))
        ios_group_children.append(fr)

    for rel in watch_swift:
        fr = oid(f"fileref:{rel}")
        bf = oid(f"bf:src:{rel}")
        name = Path(rel).name
        file_refs.append(
            f'\t\t{fr} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = "{name}"; path = "{rel}"; sourceTree = SOURCE_ROOT; }};'
        )
        build_files.append(
            f'\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fr} /* {name} */; }};'
        )
        watch_src_bfs.append((bf, name))
        watch_group_children.append(fr)

    # Extra file refs (products, plists, assets, xcconfig)
    file_refs.extend([
        f'\t\t{CONFIG_REF_ID} /* Config.xcconfig */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = Config.xcconfig; sourceTree = SOURCE_ROOT; }};',
        f'\t\t{IOS_PLIST_REF} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = OrcaCompanion/Info.plist; sourceTree = SOURCE_ROOT; }};',
        f'\t\t{IOS_ASSETS_REF} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = OrcaCompanion/Assets.xcassets; sourceTree = SOURCE_ROOT; }};',
        f'\t\t{WATCH_PLIST_REF} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = OrcaWatch/Info.plist; sourceTree = SOURCE_ROOT; }};',
        f'\t\t{WATCH_ASSETS_REF} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = OrcaWatch/Assets.xcassets; sourceTree = SOURCE_ROOT; }};',
        f'\t\t{IOS_PRODUCT_ID} /* OrcaCompanion.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = OrcaCompanion.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
        f'\t\t{WATCH_PRODUCT_ID} /* OrcaWatch.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = OrcaWatch.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
    ])

    build_files.extend([
        f'\t\t{IOS_ASSETS_BF} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {IOS_ASSETS_REF} /* Assets.xcassets */; }};',
        f'\t\t{WATCH_ASSETS_BF} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {WATCH_ASSETS_REF} /* Assets.xcassets */; }};',
        f'\t\t{IOS_PKG_BF_ID} /* OrcaCore in Frameworks */ = {{isa = PBXBuildFile; productRef = {IOS_PKG_PROD_ID} /* OrcaCore */; }};',
        f'\t\t{WATCH_PKG_BF_ID} /* OrcaCore in Frameworks */ = {{isa = PBXBuildFile; productRef = {WATCH_PKG_PROD_ID} /* OrcaCore */; }};',
        f'\t\t{EMBED_WATCH_BF_ID} /* OrcaWatch.app in Embed Watch Content */ = {{isa = PBXBuildFile; fileRef = {WATCH_PRODUCT_ID} /* OrcaWatch.app */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};',
    ])

    def fmt_list(items):
        return "\n".join(f"\t\t\t\t{x}," for x in items)

    ios_src_lines = "\n".join(f"\t\t\t\t{bf} /* {name} in Sources */," for bf, name in ios_src_bfs)
    watch_src_lines = "\n".join(f"\t\t\t\t{bf} /* {name} in Sources */," for bf, name in watch_src_bfs)

    pbxproj = f"""// !$*UTF8*$!
{{
	archiveVersion = 1;
	classes = {{
	}};
	objectVersion = 56;
	objects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
/* End PBXBuildFile section */

/* Begin PBXContainerItemProxy section */
		{WATCH_DEP_PROXY_ID} /* PBXContainerItemProxy */ = {{
			isa = PBXContainerItemProxy;
			containerPortal = {PROJECT_ID} /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = {WATCH_TARGET_ID};
			remoteInfo = OrcaWatch;
		}};
/* End PBXContainerItemProxy section */

/* Begin PBXCopyFilesBuildPhase section */
		{EMBED_WATCH_PHASE_ID} /* Embed Watch Content */ = {{
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "$(CONTENTS_FOLDER_PATH)/Watch";
			dstSubfolderSpec = 16;
			files = (
				{EMBED_WATCH_BF_ID} /* OrcaWatch.app in Embed Watch Content */,
			);
			name = "Embed Watch Content";
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXCopyFilesBuildPhase section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		{IOS_FRAMEWORKS_PHASE_ID} /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{IOS_PKG_BF_ID} /* OrcaCore in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{WATCH_FRAMEWORKS_PHASE_ID} /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{WATCH_PKG_BF_ID} /* OrcaCore in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		{MAIN_GROUP_ID} = {{
			isa = PBXGroup;
			children = (
				{CONFIG_REF_ID} /* Config.xcconfig */,
				{IOS_GROUP_ID} /* OrcaCompanion */,
				{WATCH_GROUP_ID} /* OrcaWatch */,
				{PRODUCTS_GROUP_ID} /* Products */,
			);
			sourceTree = "<group>";
		}};
		{PRODUCTS_GROUP_ID} /* Products */ = {{
			isa = PBXGroup;
			children = (
				{IOS_PRODUCT_ID} /* OrcaCompanion.app */,
				{WATCH_PRODUCT_ID} /* OrcaWatch.app */,
			);
			name = Products;
			sourceTree = "<group>";
		}};
		{IOS_GROUP_ID} /* OrcaCompanion */ = {{
			isa = PBXGroup;
			children = (
{fmt_list(ios_group_children)}
			);
			name = OrcaCompanion;
			sourceTree = "<group>";
		}};
		{WATCH_GROUP_ID} /* OrcaWatch */ = {{
			isa = PBXGroup;
			children = (
{fmt_list(watch_group_children)}
			);
			name = OrcaWatch;
			sourceTree = "<group>";
		}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		{IOS_TARGET_ID} /* OrcaCompanion */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = {IOS_CFG_LIST_ID} /* Build configuration list for PBXNativeTarget "OrcaCompanion" */;
			buildPhases = (
				{IOS_SOURCES_PHASE_ID} /* Sources */,
				{IOS_FRAMEWORKS_PHASE_ID} /* Frameworks */,
				{IOS_RESOURCES_PHASE_ID} /* Resources */,
				{EMBED_WATCH_PHASE_ID} /* Embed Watch Content */,
			);
			buildRules = (
			);
			dependencies = (
				{WATCH_DEP_ID} /* PBXTargetDependency */,
			);
			name = OrcaCompanion;
			packageProductDependencies = (
				{IOS_PKG_PROD_ID} /* OrcaCore */,
			);
			productName = OrcaCompanion;
			productReference = {IOS_PRODUCT_ID} /* OrcaCompanion.app */;
			productType = "com.apple.product-type.application";
		}};
		{WATCH_TARGET_ID} /* OrcaWatch */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = {WATCH_CFG_LIST_ID} /* Build configuration list for PBXNativeTarget "OrcaWatch" */;
			buildPhases = (
				{WATCH_SOURCES_PHASE_ID} /* Sources */,
				{WATCH_FRAMEWORKS_PHASE_ID} /* Frameworks */,
				{WATCH_RESOURCES_PHASE_ID} /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = OrcaWatch;
			packageProductDependencies = (
				{WATCH_PKG_PROD_ID} /* OrcaCore */,
			);
			productName = OrcaWatch;
			productReference = {WATCH_PRODUCT_ID} /* OrcaWatch.app */;
			productType = "com.apple.product-type.application";
		}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		{PROJECT_ID} /* Project object */ = {{
			isa = PBXProject;
			attributes = {{
				BuildIndependentTargetsInParallel = 1;
				LastSwiftUpdateCheck = 2600;
				LastUpgradeCheck = 2600;
			}};
			buildConfigurationList = {PROJ_CFG_LIST_ID} /* Build configuration list for PBXProject "OrcaWatch" */;
			compatibilityVersion = "Xcode 15.0";
			developmentRegion = zh_CN;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				zh_CN,
				Base,
			);
			mainGroup = {MAIN_GROUP_ID};
			packageReferences = (
				{PKG_REF_ID} /* XCLocalSwiftPackageReference "../Packages/OrcaCore" */,
			);
			productRefGroup = {PRODUCTS_GROUP_ID} /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				{IOS_TARGET_ID} /* OrcaCompanion */,
				{WATCH_TARGET_ID} /* OrcaWatch */,
			);
		}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
		{IOS_RESOURCES_PHASE_ID} /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{IOS_ASSETS_BF} /* Assets.xcassets in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{WATCH_RESOURCES_PHASE_ID} /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{WATCH_ASSETS_BF} /* Assets.xcassets in Resources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		{IOS_SOURCES_PHASE_ID} /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
{ios_src_lines}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
		{WATCH_SOURCES_PHASE_ID} /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
{watch_src_lines}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
		{WATCH_DEP_ID} /* PBXTargetDependency */ = {{
			isa = PBXTargetDependency;
			target = {WATCH_TARGET_ID} /* OrcaWatch */;
			targetProxy = {WATCH_DEP_PROXY_ID} /* PBXContainerItemProxy */;
		}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
		{PROJ_DEBUG_ID} /* Debug */ = {{
			isa = XCBuildConfiguration;
			baseConfigurationReference = {CONFIG_REF_ID} /* Config.xcconfig */;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CODE_SIGN_STYLE = Automatic;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				GCC_OPTIMIZATION_LEVEL = 0;
				MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
				ONLY_ACTIVE_ARCH = YES;
				SWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";
				SWIFT_OPTIMIZATION_LEVEL = "-Onone";
				SWIFT_VERSION = 6.0;
			}};
			name = Debug;
		}};
		{PROJ_RELEASE_ID} /* Release */ = {{
			isa = XCBuildConfiguration;
			baseConfigurationReference = {CONFIG_REF_ID} /* Config.xcconfig */;
			buildSettings = {{
				ALWAYS_SEARCH_USER_PATHS = NO;
				CLANG_ENABLE_MODULES = YES;
				CODE_SIGN_STYLE = Automatic;
				ENABLE_NS_ASSERTIONS = NO;
				ENABLE_STRICT_OBJC_MSGSEND = YES;
				SWIFT_COMPILATION_MODE = wholemodule;
				SWIFT_OPTIMIZATION_LEVEL = "-O";
				SWIFT_VERSION = 6.0;
			}};
			name = Release;
		}};
		{IOS_DEBUG_ID} /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = OrcaCompanion/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = iphoneos;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			}};
			name = Debug;
		}};
		{IOS_RELEASE_ID} /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = OrcaCompanion/Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = 17.0;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = iphoneos;
				SUPPORTED_PLATFORMS = "iphoneos iphonesimulator";
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 1;
			}};
			name = Release;
		}};
		{WATCH_DEBUG_ID} /* Debug */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				COMPANION_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion";
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = OrcaWatch/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion.watchkitapp";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = watchos;
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "watchos watchsimulator";
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 4;
				WATCHOS_DEPLOYMENT_TARGET = 10.0;
			}};
			name = Debug;
		}};
		{WATCH_RELEASE_ID} /* Release */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_STYLE = Automatic;
				COMPANION_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion";
				CURRENT_PROJECT_VERSION = 1;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = OrcaWatch/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 0.1.0;
				PRODUCT_BUNDLE_IDENTIFIER = "$(ORCA_BUNDLE_PREFIX).companion.watchkitapp";
				PRODUCT_NAME = "$(TARGET_NAME)";
				SDKROOT = watchos;
				SKIP_INSTALL = YES;
				SUPPORTED_PLATFORMS = "watchos watchsimulator";
				SWIFT_EMIT_LOC_STRINGS = YES;
				TARGETED_DEVICE_FAMILY = 4;
				WATCHOS_DEPLOYMENT_TARGET = 10.0;
			}};
			name = Release;
		}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		{PROJ_CFG_LIST_ID} /* Build configuration list for PBXProject "OrcaWatch" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{PROJ_DEBUG_ID} /* Debug */,
				{PROJ_RELEASE_ID} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		{IOS_CFG_LIST_ID} /* Build configuration list for PBXNativeTarget "OrcaCompanion" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{IOS_DEBUG_ID} /* Debug */,
				{IOS_RELEASE_ID} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
		{WATCH_CFG_LIST_ID} /* Build configuration list for PBXNativeTarget "OrcaWatch" */ = {{
			isa = XCConfigurationList;
			buildConfigurations = (
				{WATCH_DEBUG_ID} /* Debug */,
				{WATCH_RELEASE_ID} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		}};
/* End XCConfigurationList section */

/* Begin XCLocalSwiftPackageReference section */
		{PKG_REF_ID} /* XCLocalSwiftPackageReference "../Packages/OrcaCore" */ = {{
			isa = XCLocalSwiftPackageReference;
			relativePath = ../Packages/OrcaCore;
		}};
/* End XCLocalSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
		{IOS_PKG_PROD_ID} /* OrcaCore */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {PKG_REF_ID} /* XCLocalSwiftPackageReference "../Packages/OrcaCore" */;
			productName = OrcaCore;
		}};
		{WATCH_PKG_PROD_ID} /* OrcaCore */ = {{
			isa = XCSwiftPackageProductDependency;
			package = {PKG_REF_ID} /* XCLocalSwiftPackageReference "../Packages/OrcaCore" */;
			productName = OrcaCore;
		}};
/* End XCSwiftPackageProductDependency section */
	}};
	rootObject = {PROJECT_ID} /* Project object */;
}}
"""

    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text(pbxproj, encoding="utf-8")

    # Write shared Xcode schemes for OrcaCompanion and OrcaWatch
    schemes_dir = PROJ_DIR / "xcshareddata" / "xcschemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)

    ios_scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{IOS_TARGET_ID}" BuildableName = "OrcaCompanion.app" BlueprintName = "OrcaCompanion" ReferencedContainer = "container:OrcaWatch.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{IOS_TARGET_ID}" BuildableName = "OrcaCompanion.app" BlueprintName = "OrcaCompanion" ReferencedContainer = "container:OrcaWatch.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
"""
    watch_scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2730" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{WATCH_TARGET_ID}" BuildableName = "OrcaWatch.app" BlueprintName = "OrcaWatch" ReferencedContainer = "container:OrcaWatch.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{WATCH_TARGET_ID}" BuildableName = "OrcaWatch.app" BlueprintName = "OrcaWatch" ReferencedContainer = "container:OrcaWatch.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
"""
    (schemes_dir / "OrcaCompanion.xcscheme").write_text(ios_scheme, encoding="utf-8")
    (schemes_dir / "OrcaWatch.xcscheme").write_text(watch_scheme, encoding="utf-8")

    print(f"Generated {PROJ_DIR}")
    print(f"  OrcaCompanion swift files: {len(ios_swift)}")
    print(f"  OrcaWatch swift files:     {len(watch_swift)}")


if __name__ == "__main__":
    generate()
