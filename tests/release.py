"""Exercise the real packager against a disposable copy of a completed fit."""

import json
import os
import shutil
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

sys.path.insert(0, str(Path("fpga").resolve()))
from package import CORE, REVERSE, build, destination, generated, package


def reject(path, replacement):
    original = path.read_bytes()
    path.write_bytes(replacement)
    try:
        package(fit)
    except ValueError:
        return
    finally:
        path.write_bytes(original)
    raise AssertionError(f"Accepted changed {path}")


source = Path(sys.argv[1]).resolve()
root = Path.cwd()
with TemporaryDirectory() as directory:
    work = Path(directory)
    for name in ("rtl", "fpga", "pocket"):
        shutil.copytree(name, work / name)
    project = work / "project"
    fit = project / "output_files"
    for name in generated(source.parent):
        (project / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source.parent / name, project / name)
    shutil.copytree(source, fit)
    os.chdir(work)
    try:
        # A local note must never ship, even if it sits beside the manifests.
        (CORE / "notes.txt").write_text("local")
        package(fit)
        original = destination().read_bytes()
        existing = root / destination()
        if existing.exists() and existing.read_bytes() != original:
            raise ValueError(f"{existing.name} differs from this fit and menu. Run make package")
        with ZipFile(destination()) as archive:
            names = (
                "audio.json",
                "bitstream.rbf_r",
                "core.json",
                "data.json",
                "icon.bin",
                "info.txt",
                "input.json",
                "interact.json",
                "updaters.json",
                "variants.json",
                "video.json",
            )
            common = "Assets/pocketmatter/common/"
            expected = [common] + [f"Cores/medium-fi.PocketMatter/{name}" for name in names]
            expected += ["Platforms/_images/pocketmatter.bin", "Platforms/pocketmatter.json"]
            assert archive.namelist() == expected
            assert archive.getinfo(common).is_dir() and archive.getinfo(common).file_size == 0
            updaters = archive.read("Cores/medium-fi.PocketMatter/updaters.json")
            assert updaters == (CORE / "updaters.json").read_bytes()
            assert json.loads(updaters)["declare_ai"] == ["Codex", "Claude"]
            platform = json.loads(archive.read("Platforms/pocketmatter.json"))["platform"]
            assert platform["category"] == "Others"
            # Four spaces preserve the Pocket's columns in the Library's Markdown.
            help_text = archive.read("Cores/medium-fi.PocketMatter/info.txt").decode("ascii")
            sections = help_text.rstrip().split("\n\n")
            assert len(sections) == 6
            for table in sections[1::2]:
                assert all(line.startswith("    ") for line in table.splitlines())
        package(fit)
        assert destination().read_bytes() == original
        for path in (
            Path("rtl/store.sv"),
            project / "ap_core.qsf",
            project / "kernel.hex",
            fit / "ap_core.sta.summary",
            fit / "ap_core.rbf",
        ):
            reject(path, path.read_bytes() + b"x")
        core = CORE / "core.json"
        for field, value in (
            ("version", "0.0.0"),
            ("description", "x" * 64),
            ("date_release", "20261216"),
            ("url", ""),
            ("url", "medium-fi/pocketmatter"),
            ("platform_ids", ["other"]),
        ):
            data = json.loads(core.read_text())
            data["core"]["metadata"][field] = value
            reject(core, json.dumps(data).encode())
        reject(CORE / "updaters.json", b'{"declare_ai":"Codex"}')
        buttons = CORE / "input.json"
        data = json.loads(buttons.read_text())
        data["input"]["controllers"][0]["mappings"][0]["name"] = "x" * 20
        reject(buttons, json.dumps(data).encode())
        icon = CORE / "icon.bin"
        art = Path("pocket/Platforms/_images/pocketmatter.bin")
        reject(icon, b"\x80" + icon.read_bytes()[1:])
        reject(art, art.read_bytes()[:-2])
        reject(art, art.read_bytes()[:-1] + b"\x01")
        reject(art, bytes(521 * 165 * 2))
        help_file = CORE / "info.txt"
        reject(help_file, b"x" * 33)
        reject(help_file, b"x\n" * 33)
        help_file.write_bytes(b"Test help\n")
        package(fit)
        with ZipFile(destination()) as archive:
            for path in (help_file, icon, art):
                assert archive.read(path.relative_to("pocket").as_posix()) == path.read_bytes()
            name = (CORE / "bitstream.rbf_r").relative_to("pocket").as_posix()
            assert archive.read(name) == (fit / "ap_core.rbf").read_bytes().translate(REVERSE)
        # A compiler that exits without writing new files cannot reuse old reports.
        try:
            build(project, lambda: None, lambda: None)
        except FileNotFoundError:
            assert not (fit / "fit.json").exists() and not destination().exists()
        else:
            raise AssertionError("Reused output from a previous compile")
        print(
            "PASS release contents, repeatability, fit, metadata, artwork, help and failed builds"
        )
    finally:
        os.chdir(root)
