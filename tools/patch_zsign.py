#!/usr/bin/env python3
"""Patch vendored zsign sources so they compile inside an iOS app.

Usage: patch_zsign.py <path-to-zsign-src-dir>
- rename main() -> zsign_main() so the app can call it as a library
- stub out the ideviceinstaller fork/exec path (not available on iOS)
- replace nftw()-based folder removal with a portable recursive version
- drop the /usr/bin/csreq popen() debug helper (not available on iOS)
"""
import re
import sys
from pathlib import Path

src = Path(sys.argv[1])


def edit(rel, fn):
    p = src / rel
    text = p.read_text(encoding="utf-8", errors="replace")
    new = fn(text)
    if new != text:
        p.write_text(new, encoding="utf-8")
        print(f"patched {rel}")
    else:
        print(f"WARNING: no change in {rel}")


def patch_zsign_cpp(t):
    t = t.replace(
        "int main(int argc, char* argv[])",
        'extern "C" int zsign_main(int argc, char* argv[])',
    )
    # Stub InstallSignedIpa (fork/exec ideviceinstaller) entirely.
    t = re.sub(
        r"static bool InstallSignedIpa\(const string& strOutputFile\)\n\{.*?\n\}\n",
        "static bool InstallSignedIpa(const string& strOutputFile)\n"
        "{\n\t(void)strOutputFile;\n\treturn false;\n}\n",
        t,
        count=1,
        flags=re.S,
    )
    t = t.replace("#include <sys/wait.h>\n", "")
    return t


def patch_common_h(t):
    return t.replace("#include <ftw.h>\n", "")


def patch_fs_h(t):
    return re.sub(
        r"\n\tstatic int RemoveFolderCallBack\([^\n]*\n", "\n", t, count=1
    )


def patch_fs_cpp(t):
    t = re.sub(
        r"int ZFile::RemoveFolderCallBack\(.*?\n\}\n",
        "",
        t,
        count=1,
        flags=re.S,
    )
    old = "\treturn nftw(szFolder, RemoveFolderCallBack, 64, FTW_DEPTH | FTW_PHYS);"
    new = (
        "\tDIR* dir = opendir(szFolder);\n"
        "\tif (NULL == dir) {\n"
        "\t\treturn false;\n"
        "\t}\n"
        "\tstruct dirent* ent = NULL;\n"
        "\twhile (NULL != (ent = readdir(dir))) {\n"
        "\t\tif (0 == strcmp(ent->d_name, \".\") || 0 == strcmp(ent->d_name, \"..\")) {\n"
        "\t\t\tcontinue;\n"
        "\t\t}\n"
        "\t\tstring strPath = string(szFolder) + \"/\" + ent->d_name;\n"
        "\t\tif (IsFolder(strPath.c_str())) {\n"
        "\t\t\tRemoveFolder(strPath.c_str());\n"
        "\t\t} else {\n"
        "\t\t\tremove(strPath.c_str());\n"
        "\t\t}\n"
        "\t}\n"
        "\tclosedir(dir);\n"
        "\treturn (0 == rmdir(szFolder));"
    )
    return t.replace(old, new)


def patch_signing_cpp(t):
    # Remove the csreq/popen debug block; /usr/bin/csreq does not exist on iOS.
    return re.sub(
        r"#ifndef _WIN32\n\tif \(ZFile::IsFileExists\(\"/usr/bin/csreq\"\)\) \{.*?\n\t\}\n#endif\n",
        "",
        t,
        count=1,
        flags=re.S,
    )


edit("zsign.cpp", patch_zsign_cpp)
edit("common/common.h", patch_common_h)
edit("common/fs.h", patch_fs_h)
edit("common/fs.cpp", patch_fs_cpp)
edit("signing.cpp", patch_signing_cpp)
print("done")
