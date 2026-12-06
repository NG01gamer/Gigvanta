#!/usr/bin/env python3
"""Assemble a self-contained Windows folder for a cross-compiled gigvanta.exe.

Does what windeployqt does, without needing Windows:
  * QML modules: whatever qmlimportscanner says the app imports
  * Qt plugins: platform, image formats, SQLite driver, SVG icon engine, and
    the TLS backend Qt Network loads for https (Qt 6 has no TLS code in
    Qt6Network.dll itself: without plugins/tls every https request fails)
  * DLLs: the full dependency closure, read from each PE file's import table

Fails if any DLL that isn't part of Windows itself can't be found.

  python3 installer/deploy_windows.py --exe build-win/gigvanta.exe \
      --exe build-win/gigvanta-launcher.exe \
      --qt <Qt>/6.5.3/mingw_64 --host-qt <Qt>/6.5.3/gcc_64 \
      --runtime /usr/lib/gcc/x86_64-w64-mingw32/13-posix \
      --runtime /usr/x86_64-w64-mingw32/lib --out dist/Gigvanta
"""
import argparse
import json
import pathlib
import re
import shutil
import subprocess
import sys

# Plugins a Qt module loads at run time. They are not in any import table, so
# the dependency walk below can't find them: each is deployed when the module
# that loads it is deployed.
MODULE_PLUGINS = {
    "qt6gui.dll": [
        "platforms/qwindows.dll",
        "imageformats/qsvg.dll",
        "imageformats/qico.dll",
        "imageformats/qjpeg.dll",
        "iconengines/qsvgicon.dll",
    ],
    "qt6sql.dll": ["sqldrivers/qsqlite.dll"],
    # Windows' own TLS (Schannel), plus the certificate-only backend that
    # windeployqt also ships. Not the OpenSSL backend: no OpenSSL DLLs are
    # shipped, so it could never load and would only print a warning.
    "qt6network.dll": ["tls/qschannelbackend.dll", "tls/qcertonlybackend.dll"],
}

# DLLs that ship with every supported Windows version.
SYSTEM_DLLS = {name.lower() for name in """
advapi32 authz bcrypt comctl32 comdlg32 crypt32 d2d1 d3d11 d3d12 d3d9 d3dcompiler_47
dnsapi dwmapi dwrite dxgi gdi32 imm32 iphlpapi kernel32 mpr msvcrt ncrypt netapi32
ntdll ole32 oleaut32 opengl32 secur32 setupapi shcore shell32 shlwapi user32 userenv
uxtheme version winhttp winmm winspool wtsapi32 ws2_32 rpcrt4 dbghelp powrprof cfgmgr32 propsys
""".split()}


def pe_imports(objdump, path):
    out = subprocess.run([objdump, "-p", str(path)], check=True, capture_output=True, text=True).stdout
    return re.findall(r"DLL Name: (\S+)", out)


def is_system(name):
    n = name.lower()
    return n.startswith(("api-ms-win-", "ext-ms-win-")) or n.removesuffix(".dll") in SYSTEM_DLLS


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True, action="append", type=pathlib.Path,
                    help="Executable to deploy (repeat for the launcher)")
    ap.add_argument("--qt", required=True, type=pathlib.Path, help="Windows Qt prefix (…/mingw_64)")
    ap.add_argument("--host-qt", required=True, type=pathlib.Path, help="Linux Qt prefix (…/gcc_64)")
    project = pathlib.Path(__file__).resolve().parent.parent
    ap.add_argument("--qml-root", action="append", type=pathlib.Path,
                    help="Folder to scan for QML imports (default: qml/ and launcher/)")
    ap.add_argument("--runtime", action="append", default=[], type=pathlib.Path,
                    help="Directory with the compiler's runtime DLLs (searched before Qt's bin)")
    ap.add_argument("--objdump", default="x86_64-w64-mingw32-objdump")
    ap.add_argument("--out", required=True, type=pathlib.Path)
    args = ap.parse_args()
    args.qml_root = args.qml_root or [project / "qml", project / "launcher"]

    out = args.out
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    for exe in args.exe:
        shutil.copy2(exe, out / exe.name)

    # QML modules the app imports.
    scanner = args.host_qt / "libexec" / "qmlimportscanner"
    qt_qml = args.qt / "qml"
    imports = []
    for qml_root in args.qml_root:
        imports += json.loads(subprocess.run(
            [str(scanner), "-rootPath", str(qml_root), "-importPath", str(qt_qml)],
            check=True, capture_output=True, text=True).stdout)
    module_dirs = sorted({pathlib.Path(i["path"]) for i in imports
                          if i.get("type") == "module" and i.get("path")
                          and pathlib.Path(i["path"]).is_relative_to(qt_qml)})
    # Nested modules (e.g. QtQuick.Controls.Basic.impl) are listed separately,
    # so copy each module's own files only, not its whole subtree.
    for d in module_dirs:
        dest = out / "qml" / d.relative_to(qt_qml)
        dest.mkdir(parents=True, exist_ok=True)
        for f in d.iterdir():
            if f.is_file() and f.suffix not in (".pdb", ".debug", ".qmltypes", ".prl"):
                shutil.copy2(f, dest / f.name)
    print(f"QML modules: {len(module_dirs)}")

    # Dependency closure over every PE file in the folder, plus the plugins of
    # every Qt module in it (and, in turn, their dependencies).
    search = [*args.runtime, args.qt / "bin"]
    pending = [p for p in out.rglob("*") if p.suffix.lower() in (".exe", ".dll")]
    seen = {p.name.lower() for p in pending}
    unresolved = set()
    deployed_plugins = set()
    while pending:
        for dll in pe_imports(args.objdump, pending.pop()):
            key = dll.lower()
            if key in seen or is_system(dll):
                continue
            seen.add(key)
            src = next((d / dll for d in search if (d / dll).exists()), None)
            if src is None:
                unresolved.add(dll)
                continue
            shutil.copy2(src, out / dll)
            pending.append(out / dll)
        if pending:
            continue
        for module, plugins in MODULE_PLUGINS.items():
            if module not in seen:
                continue
            for plugin in plugins:
                if plugin in deployed_plugins:
                    continue
                src = args.qt / "plugins" / plugin
                if not src.exists():
                    sys.exit(f"missing plugin {src}")
                (out / plugin).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src, out / plugin)
                deployed_plugins.add(plugin)
                pending.append(out / plugin)

    if unresolved:
        sys.exit("unresolved DLLs: " + ", ".join(sorted(unresolved)))

    size = sum(p.stat().st_size for p in out.rglob("*") if p.is_file())
    dlls = sorted(p.name for p in out.glob("*.dll"))
    print(f"Plugins ({len(deployed_plugins)}): {', '.join(sorted(deployed_plugins))}")
    print(f"DLLs next to the exe ({len(dlls)}): {', '.join(dlls)}")
    print(f"Deployed {sum(1 for _ in out.rglob('*') if _.is_file())} files, {size / 1048576:.1f} MB -> {out}")


if __name__ == "__main__":
    main()
