# SPDX-License-Identifier: MIT
"""Unit tests for the Python helpers in tools/. Run: python3 -I -m unittest discover -s tests -p 'test_*.py'
Every input is generated here; nothing from Autodesk or Microsoft is needed."""
import hashlib, importlib.util, io, json, os, shutil, struct, subprocess, sys, tempfile, time, unittest, zipfile

TOOLS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools")


def load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(TOOLS, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run(tool, *args):
    return subprocess.run([sys.executable, "-I", os.path.join(TOOLS, tool + ".py"), *args],
                          capture_output=True, text=True)


class Tmp(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def path(self, name):
        return os.path.join(self.d, name)


class PeMark(Tmp):
    def test_replaces_marker(self):
        src = self.path("in.dll")
        open(src, "wb").write(b"MZ" + bytes(62) + b"Wine builtin DLL" + bytes(64))
        r = run("pe_mark", src, self.path("out.dll"), "DXVK native  DLL")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(b"DXVK native  DLL", open(self.path("out.dll"), "rb").read())

    def test_refuses_file_without_marker(self):
        src = self.path("in.dll")
        open(src, "wb").write(b"MZ" + bytes(200))
        self.assertNotEqual(run("pe_mark", src, self.path("out.dll"), "DXVK native  DLL").returncode, 0)

    def test_refuses_wrong_length(self):
        src = self.path("in.dll")
        open(src, "wb").write(b"MZ" + bytes(62) + b"Wine builtin DLL")
        self.assertNotEqual(run("pe_mark", src, self.path("out.dll"), "short").returncode, 0)


class BottleEnv(Tmp):
    def conf(self, text):
        p = self.path("cxbottle.conf")
        open(p, "w").write(text)
        return p

    def test_set_change_remove(self):
        p = self.conf('[Bottle]\n"Description" = "Revit 2024"\n\n[EnvironmentVariables]\n"A" = "1"\n\n[Other]\n"X" = "y"\n')
        self.assertEqual(run("bottle_env", p, "A=2", "B=two words").returncode, 0)
        text = open(p).read()
        self.assertIn('"A" = "2"', text)
        self.assertIn('"B" = "two words"', text)
        self.assertIn('[Other]\n"X" = "y"', text)
        self.assertEqual(run("bottle_env", p, "-A").returncode, 0)
        self.assertNotIn('"A" =', open(p).read())

    def test_adds_missing_section(self):
        p = self.conf('[Bottle]\n"Description" = "Revit 2024"\n')
        self.assertEqual(run("bottle_env", p, "A=1").returncode, 0)
        self.assertIn('[EnvironmentVariables]\n"A" = "1"', open(p).read())

    def test_escapes_quotes_and_backslashes(self):
        p = self.conf("[EnvironmentVariables]\n")
        run("bottle_env", p, 'A=say "hi" C:\\x')
        self.assertIn('"A" = "say \\"hi\\" C:\\\\x"', open(p).read())

    def test_rerun_is_stable(self):
        p = self.conf("[EnvironmentVariables]\n")
        run("bottle_env", p, "A=1")
        first = open(p).read()
        run("bottle_env", p, "A=1")
        self.assertEqual(first, open(p).read())


class RevitIni(Tmp):
    def ini(self, lines, bom=True):
        p = self.path("Revit.ini")
        open(p, "wb").write(("\ufeff" if bom else "").encode("utf-16-le") + "\r\n".join(lines).encode("utf-16-le"))
        return p

    def read(self, p):
        return open(p, "rb").read().decode("utf-16").split("\r\n")

    def test_sets_and_adds_keeps_bom_and_orig(self):
        p = self.ini(["[Language]", "Select=en-US", "", "[Graphics]", "Antialiasing=1", ""])
        r = run("revitini", p, "Language.Select=ENU", "AppFrame.Theme=0")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = self.read(p)
        self.assertIn("Select=ENU", lines)
        self.assertIn("[AppFrame]", lines)
        self.assertTrue(open(p, "rb").read().startswith(b"\xff\xfe"))
        self.assertTrue(os.path.exists(p + ".orig"))

    def test_lf_stays_lf_and_nothing_is_added_twice(self):
        p = self.path("Revit.ini")
        open(p, "wb").write(b"\xff\xfe" + "[Language]\nSelect=en-US\n\n[Graphics]\nAntialiasing=1\n".encode("utf-16-le"))
        os.chmod(p, 0o644)
        r = run("revitini", p, "Language.Select=ENU")
        self.assertEqual(r.returncode, 0, r.stderr)
        text = open(p, "rb").read().decode("utf-16")
        self.assertEqual(text, "[Language]\nSelect=ENU\n\n[Graphics]\nAntialiasing=1\n")
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o644)

    def test_rerun_keeps_other_changes(self):
        p = self.ini(["[Language]", "Select=en-US", ""])
        run("revitini", p, "Language.Select=ENU")
        lines = self.read(p) + ["[Directories]", "ProjectPath=C:\\mine", ""]   # the user changes Options
        open(p, "wb").write(b"\xff\xfe" + "\r\n".join(lines).encode("utf-16-le"))
        run("revitini", p, "Language.Select=ENU")
        self.assertIn("ProjectPath=C:\\mine", self.read(p))
        self.assertNotIn("ProjectPath=C:\\mine", open(p + ".orig", "rb").read().decode("utf-16"))


class RevitConfig(Tmp):
    CFG = ('\ufeff<?xml version="1.0" encoding="utf-8"?>\r\n<configuration>\r\n  <appSettings>\r\n'
           '    <add key="A" value="1" />\r\n  </appSettings>\r\n</configuration>\r\n')

    def cfg(self, text=None):
        p = self.path("Revit.exe.config")
        with open(p, "wb") as fh:
            fh.write((self.CFG if text is None else text).encode("utf-8"))
        return p

    def test_adds_then_unchanged_then_changes_and_keeps_the_original(self):
        p, bak = self.cfg(), self.path("backup/Revit.exe.config.orig")
        r = run("revitconfig", p, bak, "ConfigCacheFolder", "C:\\ProgramData\\revit-macos\\rvtcfg")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "added"), r.stderr)
        with open(p, "rb") as fh:
            data = fh.read()
        self.assertTrue(data.startswith(b"\xef\xbb\xbf"))
        self.assertIn(b'    <add key="A" value="1" />\r\n    <add key="ConfigCacheFolder" '
                      b'value="C:\\ProgramData\\revit-macos\\rvtcfg" />\r\n  </appSettings>', data)
        with open(bak, "rb") as fh:
            self.assertEqual(fh.read(), self.CFG.encode("utf-8"))
        r = run("revitconfig", p, bak, "ConfigCacheFolder", "C:\\ProgramData\\revit-macos\\rvtcfg")
        self.assertEqual(r.stdout.strip(), "unchanged")
        r = run("revitconfig", p, bak, "ConfigCacheFolder", "D:\\x")
        self.assertEqual(r.stdout.strip(), "changed")
        with open(p, "rb") as fh:
            data = fh.read()
        self.assertEqual(data.count(b"ConfigCacheFolder"), 1)
        self.assertIn(b'value="D:\\x"', data)
        with open(bak, "rb") as fh:
            self.assertEqual(fh.read(), self.CFG.encode("utf-8"))   # the original stays the original

    def test_refuses_and_leaves_the_file(self):
        for text, msg in (("<configuration></configuration>", "no <appSettings>"), ("<configuration>", "not XML"),
                          ('<configuration><appSettings><add key="K" value="1" /><add key="K" value="2" />'
                           '</appSettings></configuration>', "more than once"),
                          ("<configuration><appSettings><add key='K' value='1' /></appSettings></configuration>",
                           "edit it by hand"),
                          ('<configuration><appSettings><!-- <add key="K" value="3" /> --></appSettings>'
                           '</configuration>', "edit it by hand")):
            with self.subTest(msg):
                p = self.cfg(text)
                r = run("revitconfig", p, self.path("bak"), "K", "3")
                self.assertEqual(r.returncode, 1)
                self.assertIn(msg, r.stderr)
                with open(p, encoding="utf-8") as fh:
                    self.assertEqual(fh.read(), text)
                self.assertFalse(os.path.exists(self.path("bak")))
        r = run("revitconfig", self.path("none.config"), self.path("bak"), "K", "3")
        self.assertEqual(r.returncode, 1)


class DynamoSettings(Tmp):
    def test_creates_and_updates(self):
        p = self.path("DynamoSettings.xml")
        self.assertEqual(run("dynamo_settings", p).returncode, 0)
        text = open(p).read()
        self.assertIn("<UseHardwareAcceleration>false</UseHardwareAcceleration>", text)
        self.assertIn("<IsFirstRun>false</IsFirstRun>", text)
        self.assertIn("<EnableStaticSplashScreen>false</EnableStaticSplashScreen>", text)
        self.assertEqual(run("dynamo_settings", p).returncode, 0)
        self.assertEqual(open(p).read().count("IsRevitBackgroundPreviewActive"), 1)
        self.assertEqual(open(p).read().count("EnableStaticSplashScreen"), 2)   # one element: open and close tag


class Odis(Tmp):
    def test_list_and_get(self):
        os.makedirs(self.path("manifest"))
        os.makedirs(self.path("x64/A"))
        open(self.path("manifest/app.RVT.xml"), "w").write(
            '<Packages><Package name="A" installAs="x" path="x64/A/pkg.A.xml"/></Packages>')
        open(self.path("x64/A/pkg.A.xml"), "w").write(
            '<Package><InstallFile type="MSI" file="x64/A/A.msi" installParams="P=1 &amp; Q"/></Package>')
        r = run("odis", "get", self.d, "A")
        self.assertEqual(r.stdout.strip().split("\t"), ["A", "x", "MSI", "x64/A/A.msi", "P=1 & Q"])
        self.assertNotEqual(run("odis", "get", self.d, "B").returncode, 0)
        self.assertNotEqual(run("odis", "frobnicate", self.d).returncode, 0)

    def test_get_finds_a_dependency(self):  # 2027: Geospatial Coordinate Systems only under RealDWG Shared's <Dependencies>
        for d in ("manifest", "x64/A", "x64/G"):
            os.makedirs(self.path(d))
        open(self.path("manifest/app.RVT.xml"), "w").write(
            '<Packages><Package name="A" installAs="core" path="x64/A/pkg.A.xml"/></Packages>')
        open(self.path("x64/A/pkg.A.xml"), "w").write(
            '<Package><InstallFile type="ADIX" file="x64/A/A.adix"/><Dependencies>'
            '<Package installAs="core" name="G S" external="true" path="x64/G/pkg.G.xml"/>'
            '<Package installAs="core" name="Gone" external="true" path="x64/N/pkg.N.xml"/></Dependencies></Package>')
        open(self.path("x64/G/pkg.G.xml"), "w").write('<Package><InstallFile type="ADIX" file="x64/G/G.adix"/></Package>')
        r = run("odis", "get", self.d, "G S", "A")
        self.assertEqual([l.split("\t")[:4] for l in r.stdout.strip().split("\n")],
                         [["G S", "core", "ADIX", "x64/G/G.adix"], ["A", "core", "ADIX", "x64/A/A.adix"]])
        self.assertNotEqual(run("odis", "get", self.d, "Gone").returncode, 0)   # its pkg.*.xml is not there
        self.assertEqual(run("odis", "list", self.d).stdout.count("\n"), 1)       # list: the manifest's own only

    def test_several_manifests_read_rvt(self):  # 2021: an app.*.xml per package, app.RVT.xml lists them all
        os.makedirs(self.path("manifest"))
        os.makedirs(self.path("x64/A"))
        open(self.path("manifest/app.RVT.xml"), "w").write(
            '<Packages><Package name="A" installAs="x" path="x64/A/pkg.A.xml"/></Packages>')
        open(self.path("manifest/app.Other.xml"), "w").write('<Packages></Packages>')
        open(self.path("x64/A/pkg.A.xml"), "w").write('<Package><InstallFile type="MSI" file="x64/A/A.msi"/></Package>')
        self.assertEqual(run("odis", "list", self.d).stdout.split("\t")[0], "A")


class Adix(Tmp):
    def adix(self, names):
        p = self.path("p.adix")
        with zipfile.ZipFile(p, "w") as z:
            for n in names:
                z.writestr(n, b"x")
        return p

    def test_files_into_drive_c(self):
        drive = self.path("drive_c")
        r = run("adix", "files", self.adix(["VFS/ProgramFilesX64/Autodesk/a.txt", "AppxManifest.xml"]), drive)
        self.assertEqual(r.stdout.strip(), "1")
        self.assertTrue(os.path.exists(os.path.join(drive, "Program Files/Autodesk/a.txt")))

    def test_files_skip_other_languages(self):  # language folders right under the given folder; other folders whole
        drive, rd = self.path("drive_c"), "VFS/ProgramFilesX64/Autodesk/Revit 2027/"
        p = self.adix([rd + "de-DE/a.dll", rd + "ru-RU/a.dll", rd + "en-US/a.dll", rd + "Revit.exe",
                       rd + "AddIns/X/de-DE/b.dll", rd + "pt-BR.txt"])
        r = run("adix", "files", p, drive, "Program Files/Autodesk/Revit 2027", "en-US", "RU-ru")   # any case
        self.assertEqual(r.stdout.strip(), "5 1")
        base = os.path.join(drive, "Program Files/Autodesk/Revit 2027")
        self.assertFalse(os.path.exists(os.path.join(base, "de-DE")))
        for f in ("ru-RU/a.dll", "en-US/a.dll", "Revit.exe", "AddIns/X/de-DE/b.dll", "pt-BR.txt"):
            self.assertTrue(os.path.exists(os.path.join(base, f)), f)

    def test_files_languages_need_a_kept_one(self):  # a folder without a language to keep is a usage error
        r = run("adix", "files", self.adix([]), self.path("drive_c"), "Program Files/Autodesk/Revit 2027")
        self.assertNotEqual(r.returncode, 0)

    def test_refuses_dotdot(self):
        r = run("adix", "files", self.adix(["VFS/ProgramFilesX64/../../evil.txt"]), self.path("drive_c"))
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(os.path.exists(self.path("evil.txt")))


class WinShortcut(Tmp):
    def test_info(self):
        lnk = bytearray(b"\x4c\x00\x00\x00" + bytes(16))
        lnk += struct.pack("<I", 0x20 | 0x40 | 0x80)    # has arguments, icon, unicode
        lnk += bytes(76 - len(lnk))
        for s in ("/viewer /language ENU", "C:\\Revit.ico"):
            lnk += struct.pack("<H", len(s)) + s.encode("utf-16-le")
        p = self.path("Revit.lnk")
        open(p, "wb").write(bytes(lnk))
        r = run("win_shortcut", "info", p)
        self.assertEqual(r.stdout.rstrip("\n").split("\t"), ["", "/viewer /language ENU", "C:\\Revit.ico"])


class GenForwards(Tmp):
    GEN = os.path.join(TOOLS, "shims", "ncryptshim", "gen_forwards.py")

    def test_writes_the_three_files(self):
        open(self.path("exports.txt"), "w").write("NCryptImportKey\nNCryptDeleteKey\nBCryptEncrypt\n")
        r = subprocess.run([sys.executable, "-I", self.GEN, self.path("exports.txt"), self.path("gen")],
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("forwards=1 bcrypt-forwarders=1", r.stdout)
        self.assertIn("jmp *__real_NCryptDeleteKey(%rip)", open(self.path("gen/forwards.S")).read())
        d = open(self.path("gen/ncrypt.def")).read()
        self.assertIn("    NCryptImportKey\n", d)
        self.assertIn("    BCryptEncrypt = bcrypt.BCryptEncrypt", d)

    def test_missing_exports_file(self):
        r = subprocess.run([sys.executable, "-I", self.GEN, self.path("none.txt"), self.path("gen")],
                           capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("gen_forwards:", r.stderr)



class InstallerSource(Tmp):
    def setUp(self):
        super().setUp()
        self.inp = self.path("in"); self.dl = self.path("dl"); os.makedirs(self.inp); os.makedirs(self.dl)
        self.sums = self.path("CHECKSUMS.txt"); open(self.sums, "w").close()
        self.hashes = self.path("hashes.tsv"); self.src = self.path("source.json")

    def put(self, d, name, data=b"x"):
        p = os.path.join(d, name); os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f: f.write(data)
        return p

    def create_installer(self, d, year, base, updates=(), release="1", build="9"):
        """A fake Create Installer: a zip (7zz reads zips) with collection.xml and an update manifest."""
        p = os.path.join(d, f"Create_Installer_RVT_{year}_{release}_English_WIN64.exe")
        with zipfile.ZipFile(p, "w") as z:
            z.writestr("collection.xml", "<C><BrowserImageUrl>" + ";".join(
                f"https://dds.autodesk.com/x/{b}" for b in base) + "</BrowserImageUrl></C>")
            if updates:
                z.writestr("B/setup_ext.xml", '<E><Package sourceDir="U"/></E>')
                z.writestr("B/U/setup.xml", f"<S><BuildNumber>{build}</BuildNumber><Payload>" + "".join(
                    f'<File checkSum="{s}" sizePacked="{n}">https://dds.autodesk.com/u/{u}</File>' for u, n, s in updates)
                    + "</Payload></S>")
        return p

    def resolve(self, year="2025"):
        r = run("installer_source", "resolve", year, self.inp, self.dl, self.sums, self.src)
        return r, (json.load(open(self.src)) if os.path.exists(self.src) else None)

    def tool(self, *a):
        return run("installer_source", *a)

    def names(self, s, role):
        return [os.path.basename(f["path"]) for f in s["files"] if f["role"] == role]

    def extract(self, s):
        return [os.path.basename(f["path"]) for f in s["files"] if f.get("extract")]

    def test_create_installer_extracts_the_payload_not_the_downloader(self):
        self.create_installer(self.inp, "2025", ["RVT_2025_B_001_002.exe", "RVT_2025_B_002_002.7z"])
        r, s = self.resolve()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.extract(s), ["RVT_2025_B_002_002.7z"])

    def test_create_installer_picks_its_own_base_not_a_stale_set(self):
        self.create_installer(self.inp, "2025", ["RVT_2025_B_001_002.exe", "RVT_2025_B_002_002.7z"])
        self.put(self.inp, "RVT_2025_A_001_002.exe"); self.put(self.inp, "RVT_2025_A_002_002.7z")
        self.put(self.dl, "RVT_2025_B_001_002.exe"); self.put(self.dl, "RVT_2025_B_002_002.7z")
        r, s = self.resolve()
        self.assertEqual([f["path"] for f in s["files"] if f["role"] == "base"],
                         [os.path.join(self.dl, "RVT_2025_B_001_002.exe"), os.path.join(self.dl, "RVT_2025_B_002_002.7z")])
        self.assertIn("complete=1", r.stdout)

    def test_base_to_download_goes_to_downloads(self):
        self.create_installer(self.inp, "2025", ["RVT_2025_B_002_002.7z"])
        r, s = self.resolve()
        f = [f for f in s["files"] if f["role"] == "base"][0]
        self.assertEqual((f["path"], f["url"]), (os.path.join(self.dl, "RVT_2025_B_002_002.7z"), "https://dds.autodesk.com/x/RVT_2025_B_002_002.7z"))
        self.assertIn("complete=0", r.stdout)

    def test_several_create_installers_the_newest_build_wins(self):
        # sort -V puts 2024_3 after 2024_3_6; the update build decides
        new = self.create_installer(self.inp, "2024", ["RVT_2024_B.7z"], [("u36.exe", 1, "ab")], "3_6", "24.3.60.12")
        self.create_installer(self.inp, "2024", ["RVT_2024_A.7z"], [("u3.exe", 1, "cd")], "3", "24.3.0.30")
        r, s = self.resolve("2024")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([f["path"] for f in s["files"] if f["role"] == "create-installer"], [new])
        self.assertEqual(self.names(s, "base"), ["RVT_2024_B.7z"])
        self.assertIn("using Create_Installer_RVT_2024_3_6_English_WIN64.exe (build 24.3.60.12)", r.stderr)

    def test_an_unreadable_create_installer_next_to_a_good_one_is_skipped(self):
        good = self.create_installer(self.inp, "2024", ["RVT_2024_B.7z"], [("u.exe", 1, "ab")], "3", "24.3.0.30")
        self.put(self.inp, "Create_Installer_RVT_2024_9_English_WIN64.exe", b"junk")
        r, s = self.resolve("2024")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([f["path"] for f in s["files"] if f["role"] == "create-installer"], [good])

    def test_create_installer_without_a_base_list_is_an_error(self):
        self.create_installer(self.inp, "2025", [])
        r, _ = self.resolve()
        self.assertEqual(r.returncode, 1); self.assertIn("full installer", r.stderr)

    def test_parts_must_sit_together(self):
        self.put(self.inp, "Revit_2023_G1_Win_64bit_dlm_001_002.sfx.exe"); self.put(self.dl, "Revit_2023_G1_Win_64bit_dlm_002_002.sfx.exe")
        r, s = self.resolve("2023")
        self.assertEqual(s["kind"], "parts"); self.assertIn("complete=0", r.stdout)

    def test_a_complete_set_in_downloads_beats_an_incomplete_one_in_input(self):
        self.put(self.inp, "Revit_2023_A_dlm_001_002.sfx.exe")
        self.put(self.dl, "Revit_2023_B_dlm_001_002.sfx.exe"); self.put(self.dl, "Revit_2023_B_dlm_002_002.sfx.exe")
        r, s = self.resolve("2023")
        self.assertIn("complete=1", r.stdout); self.assertEqual(self.extract(s), ["Revit_2023_B_dlm_001_002.sfx.exe"])

    def test_archive_without_create_installer(self):
        self.put(self.inp, "RVT_2025_NA_win_db_001_002.exe", b"s"); self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"big" * 10)
        self.put(self.inp, "update/Revit_2025_10.exe"); self.put(self.inp, "update/Revit_2025_9.exe")
        r, s = self.resolve()
        self.assertEqual((s["kind"], self.extract(s)), ("archive", ["RVT_2025_NA_win_db_002_002.zip"]))
        self.assertEqual(self.names(s, "update"), ["Revit_2025_9.exe", "Revit_2025_10.exe"])   # as sort -V

    def test_a_downloader_without_its_payload(self):
        self.put(self.inp, "RVT_2025_NA_win_db_001_002.exe")
        r, s = self.resolve()
        self.assertEqual((s["kind"], s["problem"]), ("archive", "payload")); self.assertIn("complete=0", r.stdout)

    def test_finalize_gives_a_stable_source_id_and_lists_unknown_sums(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"payload")
        self.resolve(); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 0)
        s = json.load(open(self.src)); self.assertEqual(s["unknown"], ["RVT_2025_NA_win_db_002_002.zip"])
        self.resolve(); self.tool("finalize", self.src, self.hashes)
        self.assertEqual(json.load(open(self.src))["source_id"], s["source_id"]); self.assertIsNotNone(s["source_id"])

    def test_finalize_prints_checking_for_known_sums(self):
        p = self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"payload")
        open(self.sums, "w").write(hashlib.sha256(b"payload").hexdigest() + "  revit2025/RVT_2025_NA_win_db_002_002.zip  (x)\n")
        self.resolve(); r = self.tool("finalize", self.src, self.hashes)
        self.assertEqual(r.stdout, ">> checking RVT_2025_NA_win_db_002_002.zip\n")
        open(p, "wb").write(b"payloaX")
        self.resolve(); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 4)

    def test_update_conflict_and_equal_copies(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip")
        self.put(self.inp, "update/U.exe", b"one"); self.put(self.dl, "update/U.exe", b"one")
        self.resolve(); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 0)
        dot = self.path("dot.json"); shutil.copy(self.src, dot)
        self.resolve(); self.assertEqual(self.tool("compare", self.src, dot, self.hashes).stdout.strip(), "match")
        self.put(self.dl, "update/U.exe", b"two")
        self.resolve(); r = self.tool("finalize", self.src, self.hashes)
        self.assertEqual(r.returncode, 4); self.assertIn("U.exe", r.stderr)

    def test_two_copies_of_a_manifest_update(self):
        good = hashlib.sha256(b"u1").hexdigest()
        self.create_installer(self.inp, "2025", ["RVT_2025_B_002_002.7z"], [("U1.exe", 2, good)])
        self.put(self.dl, "RVT_2025_B_002_002.7z"); self.put(self.inp, "update/U1.exe", b"u1"); self.put(self.dl, "update/U1.exe", b"u1")
        self.resolve(); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 0)
        self.assertEqual(self.names(json.load(open(self.src)), "update"), ["U1.exe"])
        self.put(self.dl, "update/U1.exe", b"u2")
        self.resolve(); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 4)

    def test_compare_all_present(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"A")
        self.resolve(); self.tool("finalize", self.src, self.hashes)
        dot = self.path("dot.json"); shutil.copy(self.src, dot)
        self.assertEqual(self.tool("compare", self.src, dot, self.hashes).stdout.strip(), "match")
        self.put(self.inp, "update/U2.exe", b"new"); self.resolve()
        self.assertTrue(self.tool("compare", self.src, dot, self.hashes).stdout.startswith("mismatch"))

    def test_compare_create_installer_with_the_base_deleted(self):
        self.create_installer(self.inp, "2025", ["RVT_2025_B_002_002.7z"])
        self.put(self.dl, "RVT_2025_B_002_002.7z", b"base"); self.put(self.inp, "update/U1.exe", b"u1")
        self.resolve(); self.tool("finalize", self.src, self.hashes)
        dot = self.path("dot.json"); shutil.copy(self.src, dot)
        os.remove(os.path.join(self.dl, "RVT_2025_B_002_002.7z"))
        self.resolve(); self.assertEqual(self.tool("compare", self.src, dot, self.hashes).stdout.strip(), "match")
        self.put(self.inp, "update/U9.exe", b"added")          # the case of the last spec review
        self.resolve(); self.assertTrue(self.tool("compare", self.src, dot, self.hashes).stdout.startswith("mismatch"))
        os.remove(os.path.join(self.inp, "update", "U9.exe")); self.put(self.inp, "update/U1.exe", b"u!")   # same size
        self.resolve(); self.assertTrue(self.tool("compare", self.src, dot, self.hashes).stdout.startswith("mismatch"))
        os.remove(os.path.join(self.inp, "update", "U1.exe"))
        self.resolve(); self.assertTrue(self.tool("compare", self.src, dot, self.hashes).stdout.startswith("mismatch"))

    def test_only_updates_left(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"base"); self.put(self.inp, "update/U1.exe", b"u1")
        self.resolve(); self.tool("finalize", self.src, self.hashes)
        dot = self.path("dot.json"); shutil.copy(self.src, dot)
        os.remove(os.path.join(self.inp, "RVT_2025_NA_win_db_002_002.zip"))
        r, s = self.resolve(); self.assertEqual((r.returncode, s["kind"]), (0, "updates-only"))
        self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 0)
        self.assertIsNone(json.load(open(self.src))["source_id"])            # never a source for a fresh unpack
        self.resolve(); self.assertEqual(self.tool("compare", self.src, dot, self.hashes).stdout.strip(), "match")
        self.put(self.inp, "update/U2.exe", b"u2"); self.resolve()
        self.assertTrue(self.tool("compare", self.src, dot, self.hashes).stdout.startswith("mismatch"))
        self.put(self.dl, "update/U2.exe", b"other"); self.resolve()
        self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 4)
        os.remove(os.path.join(self.dl, "update", "U2.exe"))
        r, _ = self.resolve(); self.assertIn("complete=0", r.stdout)                      # never a complete installer
        self.assertFalse(json.loads(self.tool("detect", self.inp).stdout)["complete"])

    def test_downloader_left_with_updates(self):
        self.put(self.inp, "RVT_2025_NA_win_db_001_002.exe"); self.put(self.inp, "update/U1.exe", b"u1")
        r, s = self.resolve()
        self.assertEqual((s["kind"], s["problem"], self.names(s, "update")), ("updates-only", "payload", ["U1.exe"]))
        self.assertIn("complete=0", r.stdout)

    def test_known_sum_of_a_local_update_is_checked(self):
        self.put(self.inp, "RVT_2024_NA_win_db_002_002.zip"); self.put(self.inp, "update/Revit_2024_3_6.exe", b"broken")
        open(self.sums, "w").write("0" * 64 + "  revit2024/update/Revit_2024_3_6.exe  (x)\n")
        self.resolve("2024"); self.assertEqual(self.tool("finalize", self.src, self.hashes).returncode, 4)

    def test_compare_without_any_source(self):
        self.resolve()
        dot = self.path("dot.json"); json.dump({"kind": "archive", "files": [], "source_id": "x", "manifest_id": None}, open(dot, "w"))
        self.assertEqual(self.tool("compare", self.src, dot, self.hashes).stdout.strip(), "nosource")

    def test_compare_refuses_an_unreadable_dot_source(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip"); self.resolve()
        bad = self.path("bad.json"); open(bad, "w").write("{")
        self.assertEqual(self.tool("compare", self.src, bad, self.hashes).returncode, 1)

    def test_hash_cache_sees_a_same_size_change_in_the_same_second(self):
        p = self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"AAAA"); self.resolve(); self.tool("finalize", self.src, self.hashes)
        a = json.load(open(self.src))["source_id"]; st = os.stat(p)
        open(p, "wb").write(b"BBBB"); os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns + 1))
        self.resolve(); self.tool("finalize", self.src, self.hashes)
        self.assertNotEqual(json.load(open(self.src))["source_id"], a)

    def test_two_writers_of_the_hash_cache(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"x" * 100000); self.resolve()
        a = self.path("a.json"); b = self.path("b.json"); shutil.copy(self.src, a); shutil.copy(self.src, b)
        for _ in range(10):
            ps = [subprocess.Popen([sys.executable, "-I", os.path.join(TOOLS, "installer_source.py"), "finalize", x, self.hashes],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) for x in (a, b)]
            self.assertEqual([q.wait() for q in ps], [0, 0])

    def test_detect(self):
        self.put(self.inp, "Revit_2020_G1_Win_64bit_r3_dlm_002_003.sfx.exe"); self.put(self.inp, "Revit_2020_G1_Win_64bit_r3_dlm_003_003.sfx.exe")
        d = json.loads(self.tool("detect", self.inp).stdout)
        self.assertEqual((d["year"], d["kind"], d["complete"]), ("2020", "parts", False))
        self.assertEqual(d["missing"], ["Revit_2020_G1_Win_64bit_r3_dlm_001_003.sfx.exe"])   # a missing first part too

    def test_detect_create_installer_alone_is_downloadable_not_complete(self):
        self.create_installer(self.inp, "2026", ["RVT_2026_B_002_002.7z"])
        d = json.loads(self.tool("detect", self.inp).stdout)
        self.assertEqual((d["year"], d["kind"], d["complete"], d["downloadable"]), ("2026", "create-installer", False, True))

    def test_detect_several_years_in_one_folder(self):
        self.create_installer(self.inp, "2025", ["RVT_2025_B_002_002.7z"]); self.create_installer(self.inp, "2027", ["RVT_2027_B_002_002.7z"])
        self.put(self.inp, "Revit_2020_G1_Win_64bit_house.rvt"); self.put(self.inp, "Create_Installer_RVT_2026_5_English_WIN64.exe.crdownload")
        got = [json.loads(self.tool("detect", self.inp, "", *y).stdout) for y in ([], ["2027"], ["2024"])]
        self.assertEqual([d["year"] for d in got], ["2025", "2027", "2025"])   # a year that is not there: the first one
        self.assertEqual([d["years"] for d in got], [["2025", "2027"]] * 3)
        self.assertEqual(got[1]["missing"], ["RVT_2027_B_002_002.7z"])

    def test_full_installers_of_two_years_in_one_folder(self):
        old = [f"Revit_2020_G1_Win_64bit_dlm_00{i}_002.sfx.exe" for i in (1, 2)]; new = [n.replace("2020", "2023") for n in old]
        for n in old + new:
            self.put(self.inp, n)
        d = json.loads(self.tool("detect", self.inp, "", "2023").stdout)
        self.assertEqual((d["year"], d["complete"], [f["name"] for f in d["files"]]), ("2023", True, new))
        self.assertEqual(self.names(self.resolve("2023")[1], "base"), new)
        self.assertEqual(self.names(self.resolve("2024")[1], "base"), [])

    def test_archives_of_two_years_in_one_folder(self):
        self.put(self.inp, "RVT_2025_NA_win_db_002_002.zip", b"big" * 10); self.put(self.inp, "RVT_2024_NA_win_db_002_002.zip", b"s")
        self.assertEqual(self.names(self.resolve("2024")[1], "base"), ["RVT_2024_NA_win_db_002_002.zip"])

LOCK = """version = 1
[[package]]
name = "root"
version = "0.1.0"
source = { virtual = "." }
dependencies = [
    { name = "httpx" },
    { name = "mcp", extra = ["cli"] },
]
[package.optional-dependencies]
test = [{ name = "pytest" }]

[[package]]
name = "httpx"
version = "0.28.1"
source = { registry = "https://pypi.org/simple" }
dependencies = [{ name = "anyio" }, { name = "winonly", marker = "sys_platform == 'win32'" }]
sdist = { url = "https://x/httpx.tar.gz", hash = "sha256:aa" }
wheels = [{ url = "https://x/httpx.whl", hash = "sha256:bb" }]

[[package]]
name = "mcp"
version = "1.30.0"
source = { registry = "https://pypi.org/simple" }
dependencies = [{ name = "anyio" }, { name = "old", marker = "python_full_version < '3.13'" }]
wheels = [{ url = "https://x/mcp.whl", hash = "sha256:cc" }]
[package.optional-dependencies]
cli = [{ name = "typer" }, { name = "newer", marker = "python_full_version < '3.15' and platform_python_implementation != 'PyPy'" }]

[[package]]
name = "anyio"
version = "4.15.1"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/anyio.whl", hash = "sha256:dd" }]

[[package]]
name = "typer"
version = "1.0"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/typer-mac.whl", hash = "sha256:ee" }, { url = "https://x/typer-win.whl", hash = "sha256:ff" }]

[[package]]
name = "newer"
version = "2.0"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/newer.whl", hash = "sha256:11" }]

[[package]]
name = "old"
version = "1.0"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/old.whl", hash = "sha256:22" }]

[[package]]
name = "winonly"
version = "1.0"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/win.whl", hash = "sha256:33" }]

[[package]]
name = "pytest"
version = "9.0.3"
source = { registry = "https://pypi.org/simple" }
wheels = [{ url = "https://x/pytest.whl", hash = "sha256:44" }]
"""


class PythonMcpRequirements(Tmp):
    """tools/gen_python_mcp_requirements.py: the pinned packages for python-build-standalone 3.14 on macOS arm64. A
    maintainer's tool for a new pin, run with Python 3.11 or newer (tomllib): skipped under the system 3.9."""
    def gen(self):
        if sys.version_info < (3, 11):
            self.skipTest("tomllib needs Python 3.11")
        open(self.path("uv.lock"), "w").write(LOCK)
        return run("gen_python_mcp_requirements", self.path("uv.lock"))

    def test_follows_the_root_with_the_cli_extra_and_markers(self):
        r = self.gen()
        self.assertEqual(r.returncode, 0, r.stderr)
        names = [l.split("==")[0] for l in r.stdout.splitlines() if l and not l.startswith("#")]
        self.assertEqual(names, ["anyio", "httpx", "mcp", "newer", "typer"])   # sorted; no old, winonly, pytest

    def test_every_file_hash_of_a_package(self):
        lines = self.gen().stdout.splitlines()
        self.assertIn("httpx==0.28.1 --hash=sha256:aa --hash=sha256:bb", lines)
        self.assertIn("typer==1.0 --hash=sha256:ee --hash=sha256:ff", lines)

    def test_deterministic(self):
        self.assertEqual(self.gen().stdout, self.gen().stdout)

    def test_the_committed_file(self):
        txt = open(os.path.join(TOOLS, "python-mcp-requirements.txt")).read()
        self.assertIn("6ca46b3ea96a8f7cce9894cf865d8f19ca2c549d", txt.splitlines()[0])
        pins = [l for l in txt.splitlines() if l and not l.startswith("#")]
        self.assertTrue(any(l.startswith("mcp==1.30.0 ") for l in pins))
        self.assertTrue(any(l.startswith("httpx==0.28.1 ") for l in pins))
        self.assertTrue(all("--hash=sha256:" in l for l in pins))


class PyrevitIni(Tmp):
    """tools/pyrevit_ini.py: one key of pyRevit's pyRevit_config.ini, everything else byte for byte."""
    INI = "[core]\nbincache = true\n\n[routes]\nEnabled = True\ncore_api = false\n\n[telemetry]\nactive = false\n"

    def ini(self, text=None, crlf=False):
        t = self.INI if text is None else text
        with open(self.path("c.ini"), "wb") as f:
            f.write((t.replace("\n", "\r\n") if crlf else t).encode())
        return self.path("c.ini")

    def text(self):
        with open(self.path("c.ini"), "rb") as f:
            return f.read().decode()

    def test_replaces_a_key_in_any_case(self):
        p = self.ini()
        self.assertEqual(run("pyrevit_ini", "set", p, "routes", "enabled", "true").returncode, 0)
        self.assertEqual(self.text(), self.INI.replace("Enabled = True", "enabled = true"))

    def test_adds_a_key_at_the_end_of_its_section(self):
        p = self.ini()
        run("pyrevit_ini", "set", p, "routes", "host", '"127.0.0.1"')
        self.assertEqual(self.text(), self.INI.replace("core_api = false\n", 'core_api = false\nhost = "127.0.0.1"\n'))

    def test_adds_a_section(self):
        p = self.ini()
        run("pyrevit_ini", "set", p, "revit-mcp-python.extension", "disabled", "false")
        self.assertEqual(self.text(), self.INI + "\n[revit-mcp-python.extension]\ndisabled = false\n")

    def test_crlf_stays_crlf(self):
        p = self.ini(crlf=True)
        run("pyrevit_ini", "set", p, "routes", "port", "48884")
        self.assertNotIn("\n", self.text().replace("\r\n", ""))
        self.assertIn("port = 48884\r\n", self.text())

    def test_get(self):
        p = self.ini()
        r = run("pyrevit_ini", "get", p, "ROUTES", "enabled")
        self.assertEqual((r.returncode, r.stdout), (0, "True\n"))
        self.assertEqual(run("pyrevit_ini", "get", p, "routes", "host").returncode, 1)

    def test_missing_file(self):
        self.assertEqual(run("pyrevit_ini", "set", self.path("none.ini"), "routes", "port", "1").returncode, 1)

    def test_duplicates_become_one_line(self):
        p = self.ini("[routes]\nhost = \"127.0.0.1\"\nenabled = true\nHost = \"0.0.0.0\"\n")
        run("pyrevit_ini", "set", p, "routes", "host", '"127.0.0.1"')
        self.assertEqual(self.text(), '[routes]\nhost = "127.0.0.1"\nenabled = true\n')

    def test_last_line_without_its_line_end(self):
        p = self.ini("[routes]\nport = 48884\n[core]\nbincache = false")
        run("pyrevit_ini", "set", p, "core", "checkupdates", "false")
        self.assertEqual(self.text(), "[routes]\nport = 48884\n[core]\nbincache = false\ncheckupdates = false\n")

    def test_get_takes_the_last_like_pyrevit(self):
        p = self.ini("[routes]\nhost = \"127.0.0.1\"\nhost = \"0.0.0.0\"\n")
        self.assertEqual(run("pyrevit_ini", "get", p, "routes", "host").stdout, '"0.0.0.0"\n')


class PythonMcpRun(Tmp):
    """tools/python_mcp_run.py: runs upstream main.py with a fixed endpoint and the pairing token from a pipe."""
    TOKEN = "0123456789abcdef" * 4
    MAIN = (
        "import os, sys, json\n"
        "import revit_mcp.pairing as p\n"
        "lock = int(os.environ.get('TEST_LOCK_FD', '-1'))\n"
        "try:\n    os.fstat(lock); closed = False\nexcept OSError:\n    closed = True\n"
        "sys.stderr.write(json.dumps({'host': os.environ.get('REVIT_HOST'), 'port': os.environ.get('REVIT_PORT'),\n"
        "    'token': p.get_token(), 'argv': sys.argv, 'environ': dict(os.environ), 'lock_closed': closed}) + '\\n')\n"
        "print(json.dumps({'jsonrpc': '2.0'}))\n")

    def setUp(self):
        super().setUp()
        os.makedirs(self.path("src/revit_mcp"))
        open(self.path("src/revit_mcp/__init__.py"), "w").close()
        with open(self.path("src/revit_mcp/pairing.py"), "w") as f:
            f.write("def get_token():\n    raise RuntimeError('DPAPI')\n")
        with open(self.path("src/main.py"), "w") as f:
            f.write(self.MAIN)

    def wrap(self, token=None, env=None):
        r, w = os.pipe()
        os.write(w, ((self.TOKEN if token is None else token) + "\n").encode())
        os.close(w)
        lock = os.open(self.path("lock"), os.O_CREAT | os.O_RDWR)
        e = dict(os.environ, HOME=self.path("home"), TEST_LOCK_FD=str(lock), **(env or {}))
        try:
            p = subprocess.run([sys.executable, "-I", os.path.join(TOOLS, "python_mcp_run.py"), "revit-macos-python-mcp",
                                "/x/rvt2020-a", self.path("src"), "--token-fd", str(r), "--lock-fd", str(lock)],
                               capture_output=True, text=True, pass_fds=(r, lock), env=e, timeout=30)
        finally:
            os.close(r)
            os.close(lock)
        info = None
        for line in p.stderr.splitlines():
            if line.startswith("{"):
                info = json.loads(line)
        return p, info

    def test_endpoint_fixed_despite_env(self):
        p, info = self.wrap(env={"REVIT_HOST": "localhost", "REVIT_PORT": "1"})
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual((info["host"], info["port"]), ("127.0.0.1", "48884"))

    def test_token_not_in_argv_or_environ(self):
        p, info = self.wrap()
        self.assertEqual(info["token"], self.TOKEN)
        self.assertNotIn(self.TOKEN, json.dumps(info["argv"]) + json.dumps(info["environ"]))

    def test_bad_token_exit_2_stdout_empty(self):
        for bad in ("", "xyz", self.TOKEN.upper()):
            p, info = self.wrap(token=bad)
            self.assertEqual((p.returncode, p.stdout, info), (2, "", None), bad)

    def test_lock_fd_closed_before_main(self):
        p, info = self.wrap()
        self.assertTrue(info["lock_closed"])

    def test_stdout_only_from_main(self):
        p, info = self.wrap()
        self.assertEqual(p.stdout, '{"jsonrpc": "2.0"}\n')


class LeftoversTest(Tmp):
    """tools/leftovers.py: what is left over, from canned snapshots; the signals only reach a sleep of its own."""
    CX = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
    WINE = CX + "/lib/wine/x86_64-unix/wine"
    SERVER = CX + "/CrossOver-Hosted Application/wineserver"

    def setUp(self):
        super().setUp()
        self.L = load("leftovers")
        self.b = self.path("Bottles")
        os.makedirs(os.path.join(self.b, "live", "revit-macos"))
        os.environ.pop("REVIT_CLEANUP_ONLY", None)
        os.environ["REVIT_CLEANUP_AGE"] = "60"; os.environ["REVIT_GDRIVE_STUCK_AGE"] = "1800"
        self.now = 1_800_000_000

    def tearDown(self):
        for k in ("REVIT_CLEANUP_AGE", "REVIT_GDRIVE_STUCK_AGE"):
            os.environ.pop(k, None)
        super().tearDown()

    def proc(self, pid, argv, exe=None, prefix=None, age=3600, ppid=1):
        return {"pid": pid, "ppid": ppid, "start": (self.now - age) * 1000000, "exe": exe or self.WINE, "argv": argv,
                "prefix": prefix, "age": age}

    def win(self, pid, name, bottle, **kw):   # a Windows program of a bottle
        return self.proc(pid, ["C:\\windows\\system32\\" + name], prefix=os.path.join(self.b, bottle), **kw)

    def classify(self, procs, **kw):
        items, skipped = self.L.classify(procs, self.b, self.CX, now=self.now, mine=set(), **kw)
        return {i["pid"]: i["reason"] for i in items}, skipped

    def test_an_mcp_gate_whose_client_is_gone(self):
        argv = ["python3", "mcp_gate.py", "serve", "revit-macos-mcp-gate", "/b"]
        procs = [self.proc(50, argv, exe="/usr/bin/python3"), self.proc(51, argv, exe="/usr/bin/python3", ppid=700)]
        self.assertEqual(self.classify(procs)[0], {50: "parent_gone"})
        self.assertEqual(self.L.name_of(procs[0]), "MCP gate")

    def test_a_ui_server_whose_client_is_gone(self):
        argv = ["python3", "ui_server.py", "revit-macos-ui-server", "/b"]
        procs = [self.proc(50, argv, exe="/usr/bin/python3"), self.proc(51, argv, exe="/usr/bin/python3", ppid=2)]
        self.assertEqual(self.classify(procs)[0], {50: "parent_gone"})
        self.assertEqual(self.L.name_of(procs[0]), "MCP server")

    def test_orphans_of_a_bottle_without_wineserver_or_folder(self):
        procs = [self.win(10, "winedevice.exe", "probe-drag"), self.win(11, "services.exe", "live"),
                 self.proc(12, [self.SERVER], exe=self.SERVER, prefix=os.path.join(self.b, "live"))]
        self.assertEqual(self.classify(procs), ({10: "bottle_gone"}, []))   # live has its wineserver
        self.assertEqual(self.classify(procs[:2]), ({10: "bottle_gone", 11: "no_wineserver"}, []))
        self.assertEqual(self.classify(procs[:2], bottle="probe-drag")[0], {10: "bottle_gone"})

    def test_a_foreign_wineserver_neither_counts_nor_blocks(self):
        procs = [self.win(11, "services.exe", "live"), self.proc(71, [self.SERVER, "-p4"], exe=self.SERVER, prefix="/tmp/scratch/pfx"),
                 self.proc(72, ["notepad"], prefix="/tmp/scratch/pfx")]
        self.assertEqual(self.classify(procs), ({11: "no_wineserver"}, []))
        self.assertEqual(self.classify(procs, everything=True)[0], {11: "all", 71: "all", 72: "all"})

    def test_unidentified_processes_are_left_alone(self):
        procs = [self.win(10, "winedevice.exe", "live", exe=None), self.proc(11, ["conhost.exe"], prefix=None),
                 self.proc(12, ["/usr/bin/less", f"{self.b}/live/revit-macos/wineserver.log"], exe="/usr/bin/less",
                           prefix=os.path.join(self.b, "live"))]
        procs[0]["exe"] = None   # proc_pidpath could not read it
        self.assertEqual(self.classify(procs), ({}, []))   # 11 has no WINEPREFIX; 12 is no Wine program
        self.assertEqual(self.classify(procs, everything=True)[0], {11: "all"})   # --all: all of Wine, by executable

    def test_young_programs_and_a_revit_among_them(self):
        procs = [self.win(10, "winedevice.exe", "live", age=5)]
        self.assertEqual(self.classify(procs), ({}, []))
        procs = [self.win(20, "services.exe", "live"),
                 self.proc(21, ["C:\\Program Files\\Autodesk\\Revit 2027\\Revit.exe"], prefix=os.path.join(self.b, "live"))]
        self.assertEqual(self.classify(procs), ({}, [{"bottle": "live", "why": "revit_running"}]))
        items, _ = self.L.classify(procs, self.b, self.CX, everything=True, now=self.now, mine=set())
        self.assertEqual([(i["pid"], i["revit"]) for i in items], [(20, False), (21, True)])

    def test_helpers(self):
        tp = "/A/T.app/Contents/Helpers/T Trackpad.app/Contents/MacOS/T Trackpad"
        procs = [self.proc(40, [tp, "--session", "S", "--parent", "38111:Wed Oct 28 10:45:29 2026", "--engine", "/e"], exe=tp),
                 self.proc(41, ["python3", "/r/tools/python_mcp_run.py", "revit-macos-python-mcp", "/b"], exe="/usr/bin/python3"),
                 self.proc(42, ["python3", "/r/tools/python_mcp_run.py", "revit-macos-python-mcp", "/b"], exe="/usr/bin/python3", ppid=500)]
        st = time.mktime(time.strptime("Wed Oct 28 10:45:29 2026", "%a %b %d %H:%M:%S %Y")) * 1000000
        self.assertEqual(self.classify(procs, started={38111: st + 250000}.get)[0], {41: "parent_gone"})
        self.assertEqual(self.classify(procs, started={38111: st + 9000000}.get)[0], {40: "parent_gone", 41: "parent_gone"})
        self.assertEqual(self.classify(procs, started=lambda p: None)[0], {40: "parent_gone", 41: "parent_gone"})

    def beat(self, pid, started, progress):
        with open(os.path.join(self.b, "live", "revit-macos", "gdrive-warm-%d" % pid), "w") as f:
            json.dump({"pid": pid, "started": started, "progress": progress}, f)

    def test_a_warm_is_stuck_only_by_its_own_heartbeat(self):
        py = "/Library/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python"
        warm = lambda pid: self.proc(pid, ["python3", "-I", "/r/tools/gdrive.py", "warm", f"{self.b}/live", "G:\\x", "2027"],
                                     exe=py, age=7200, ppid=7)
        procs = [warm(43), warm(44), warm(45), warm(46),
                 self.proc(47, ["vim", "/r/tools/gdrive.py", "warm", f"{self.b}/live"], exe="/usr/bin/vim", age=7200),
                 self.proc(48, ["python3", "-c", "x", "/r/tools/gdrive.py", "warm", f"{self.b}/live"], exe=py, age=7200)]
        self.beat(43, self.now - 7200, self.now - 60)      # slow, but it moved a minute ago
        self.beat(44, self.now - 7200, self.now - 1900)    # nothing for 31 minutes
        self.beat(45, self.now - 90000, self.now - 90000)  # a file an earlier process of that PID left: not its own
        for p in (47, 48):
            self.beat(p, self.now - 7200, self.now - 7000)
        with open(os.path.join(self.b, "live", "revit-macos", "gdrive-warm-46"), "w") as f:
            f.write("{")   # unreadable
        self.assertEqual(self.classify(procs)[0], {44: "stuck"})   # 46 has no heartbeat it can read: not stuck
        orphan = self.proc(49, ["python3", "-I", "/r/tools/gdrive.py", "warm", f"{self.b}/live", "G:\\x", "2027"], exe=py, age=60)
        self.beat(49, self.now - 60, self.now - 1)         # moving, but no one can stop it now
        self.assertEqual(self.classify([orphan])[0], {49: "parent_gone"})
        self.assertEqual(self.classify([orphan], bottle="other")[0], {})
        self.assertEqual(self.classify(procs, bottle="other")[0], {})
        self.assertEqual(self.classify(procs, everything=True)[0], {43: "all", 44: "all", 45: "all", 46: "all"})

    def test_signals_only_reach_the_same_process(self):
        p = subprocess.Popen(["sleep", "30"])
        try:
            st, exe = self.L.identity(p.pid)
            old = {"pid": p.pid, "start": st - 1, "exe": exe, "kind": "wine"}   # the PID was taken by another process
            self.L.signal_all([old], 9)
            self.assertEqual(self.L.close([dict(old, exe="/other")]), [])
            time.sleep(0.2)
            self.assertIsNone(p.poll())
            self.assertEqual(self.L.close([dict(old, start=st)]), [])
            self.assertIsNotNone(p.wait(5))
        finally:
            if p.poll() is None:
                p.kill(); p.wait()

    def test_wine_pids_counts_another_crossover_only_when_in_doubt(self):
        exes = {1: self.SERVER, 2: "/Applications/CrossOver Preview.app/Contents/SharedSupport/CrossOver/bin/wineserver",
                3: "/usr/bin/less"}
        self.L.exe_of = exes.get
        self.assertEqual(self.L.wine_pids(self.CX, [1, 2, 3]), [1])
        self.assertEqual(self.L.wine_pids(self.CX, [1, 2, 3], keep_unknown=True), [1, 2])

    def test_snapshot_reads_this_process(self):
        me = [p for p in self.L.snapshot() if p["pid"] == os.getpid()][0]
        self.assertTrue(os.path.basename(me["exe"]).lower().startswith("python"), me["exe"])   # the kernel's path
        self.assertEqual((me["start"], me["exe"]), self.L.identity(os.getpid()))
        self.assertIn("unittest", " ".join(me["argv"]))


if __name__ == "__main__":
    unittest.main()
