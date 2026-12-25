"""Build ARM64 development bundles with xtool's Darwin SDK and ldid in WSL."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import yaml

root = Path(__file__).resolve().parent
os.chdir(root)
spec = yaml.safe_load(Path("project.yml").read_text(encoding="utf-8"))
targets = spec["targets"]
sdk_root = Path(os.environ.get("DARWIN_SDK", Path.home()/".swiftpm/swift-sdks/darwin.artifactbundle"))
swift = sdk_root/"Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift"
ldid = os.environ.get("LDID") or shutil.which("ldid") or Path.home()/"env/ios-wsl/ldid-source/ldid"
cache = Path.home()/".cache/streampick"/hashlib.sha256(bytes(root)).hexdigest()[:12]
cache.mkdir(parents=True, exist_ok=True)
dist = root.parent/"dist"
dist.mkdir(exist_ok=True)
group = spec["settings"]["base"]["APP_GROUP_ID"]


def run(*args):
    subprocess.run(args, check=True)


def expand(values, name):
    return json.loads(json.dumps(values).replace("$(APP_GROUP_ID)", group)
                      .replace("$(PRODUCT_MODULE_NAME)", name))


def compile_target(name):
    config = targets[name]
    mobile = config["platform"] == "iOS"
    platform = "iPhoneOS" if mobile else "MacOSX"
    sdk = sdk_root/f"Developer/Platforms/{platform}.platform/Developer/SDKs/{platform}.sdk"
    version = json.loads((sdk/"SDKSettings.json").read_text())["Version"]
    minimum = spec["options"]["deploymentTarget"][config["platform"]]
    triple = "arm64-apple-" + ("ios" if mobile else "macosx") + minimum
    sources = []
    for item in config["sources"]:
        if isinstance(item, str):
            path = Path(item)
            sources.extend(sorted(path.glob("*.swift")) if path.is_dir() else [path])
    exe = cache/name
    obj = exe.with_suffix(".o")
    stamp = exe.with_suffix(".sha256")
    key = hashlib.sha256(str((config, triple, version)).encode())
    for path in sources:
        key.update(path.read_bytes())
    digest = key.hexdigest()
    if exe.exists() and stamp.exists() and stamp.read_text() == digest:
        return exe
    print(f"Building {name} · {triple}", flush=True)
    args = ["swiftc", "-swift-version", "5", "-sdk", sdk, "-target", triple,
            "-module-name", name, "-module-cache-path", cache/"modules",
            "-resource-dir", swift, "-Xfrontend", "-enable-cross-import-overlays",
            "-external-plugin-path", f"{sdk_root}/OpenAppleMacrosPlugins#{sdk_root}/OpenAppleMacrosServer",
            "-whole-module-optimization", "-Onone", "-emit-object", "-o", obj]
    ld = Path.home()/"env/ios-wsl/cctools-port/cctools/ld64/src/ld/ld"
    link = [os.environ.get("DARWIN_LD", ld if ld.exists() else "ld64.lld"),
            "-no_fixup_chains", "-arch", "arm64", "-platform_version", "ios" if mobile else "macos",
            minimum, version, "-syslibroot", sdk, "-L", swift/platform.lower(),
            "-L", sdk/"usr/lib/swift", "-lSystem", "-lobjc", "-lswiftCore", "-framework", "Foundation",
            "-rpath", "/usr/lib/swift", "-o", exe, obj]
    runtime = "ios" if mobile else "osx"
    clang = sdk_root/"Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/clang"
    link.append(next(clang.glob(f"*/lib/darwin/libclang_rt.{runtime}.a")))
    if config["type"] == "app-extension":
        args.append("-application-extension")
        link.extend(["-e", "_NSExtensionMain", "-lextension"])
    obj_stamp = obj.with_suffix(".objhash")
    if not (obj.is_file() and obj_stamp.exists() and obj_stamp.read_text() == digest):
        run(*args, *sources)
        obj_stamp.write_text(digest)
    run(*link)
    stamp.write_text(digest)
    return exe


def bundle(name, base):
    config = targets[name]
    mobile = config["platform"] == "iOS"
    extension = config["type"] == "app-extension"
    directory = base/(name + (".appex" if extension else ".app"))
    contents = directory if mobile else directory/"Contents"
    bin_dir = contents if mobile else contents/"MacOS"
    bin_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(compile_target(name), bin_dir/name)
    info = expand(config["info"]["properties"], name)
    info.update(CFBundleExecutable=name, CFBundleName=name, CFBundleInfoDictionaryVersion="6.0",
                CFBundleIdentifier=config["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"],
                CFBundleShortVersionString=str(spec["settings"]["base"]["MARKETING_VERSION"]),
                CFBundleVersion=str(spec["settings"]["base"]["CURRENT_PROJECT_VERSION"]),
                CFBundlePackageType="XPC!" if extension else "APPL",
                CFBundleSupportedPlatforms=["iPhoneOS" if mobile else "MacOSX"])
    info["MinimumOSVersion" if mobile else "LSMinimumSystemVersion"] = spec["options"]["deploymentTarget"][config["platform"]]
    if mobile:
        info.update(UIDeviceFamily=[1, 2], LSRequiresIPhoneOS=True)
    (contents/"Info.plist").write_bytes(plistlib.dumps(info))
    for item in config["sources"]:
        if isinstance(item, dict) and item.get("buildPhase") == "resources":
            source = Path(item["path"])
            resources = contents if mobile else contents/"Resources"
            resources.mkdir(parents=True, exist_ok=True)
            if source.is_dir():
                shutil.copytree(source, resources, dirs_exist_ok=True)
            else:
                shutil.copy2(source, resources/source.name)
    for dep in config.get("dependencies", []):
        if dep["embed"]:
            bundle(dep["target"], contents/"PlugIns")
        else:
            tool = dep["target"]
            shutil.copy2(compile_target(tool), bin_dir/tool)
            run(ldid, "-S", bin_dir/tool)
    entitlements = cache/(name + ".entitlements")
    entitlements.write_bytes(plistlib.dumps(expand(config["entitlements"]["properties"], name)))
    run(ldid, "-S" + str(entitlements), "-w", directory)
    return directory


for platform in sys.argv[1:] or ["macOS", "iOS"]:
    if platform in targets:
        compile_target(platform)
        continue
    if platform not in ("iOS", "macOS"):
        raise SystemExit("Expected iOS or macOS")
    mobile = platform == "iOS"
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        base = Path(tmp)
        app = bundle("StreamPickMobile" if mobile else "StreamPickMac", base/"Payload" if mobile else base)
        archive = base/("StreamPick-ios.ipa" if mobile else "StreamPick-mac-arm64.zip")
        subprocess.run(["zip", "-qry", archive, "Payload" if mobile else app.name], cwd=base, check=True)
        shutil.copy2(archive, dist/archive.name)
        print("Ad hoc bundle:", dist/archive.name)
