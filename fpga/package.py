"""Check the fitted design and write one SD-root ZIP for GitHub Releases."""

import hashlib
import json
import re
import sys
from datetime import date
from pathlib import Path
from urllib.parse import urlsplit
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

CORE = Path("pocket/Cores/medium-fi.PocketMatter")
REVERSE = bytes(int(f"{i:08b}"[::-1], 2) for i in range(256))


# Only the hardware and the core version require a new compile. The Pocket
# menu and help text can change independently of the programming bytes.
def hashes(root, paths):
    return {
        p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths
    }


def sources():
    scripts = ("project.py", "tables.py", "timing.tcl", "instance.vh", "mobile.sdc")
    files = [Path("fpga") / name for name in scripts] + list(Path("rtl").glob("*.sv"))
    return {"version": metadata()["version"], "files": hashes(Path("."), files)}


def generated(project):
    names = ("ap_core.qsf", "ap_core.qpf", "core/core_top.v", "core/core_constraints.sdc")
    files = [project / name for name in names] + list(project.glob("*.hex"))
    files += [project / p.name for p in Path("rtl").glob("*.sv")]
    return hashes(project, files)


def output_files(fit):
    names = ("map.rpt", "fit.rpt", "sta.summary", "sta.rpt", "rbf")
    files = [fit / f"ap_core.{name}" for name in names]
    for check in ("setup", "hold"):
        files += [fit / f"{group}_{check}.rpt" for group in ("core", "mem_in", "mem_out")]
    return files


def metadata():
    return json.loads((CORE / "core.json").read_bytes())["core"]["metadata"]


def destination():
    meta = metadata()
    version = meta["version"]
    for key in ("author", "shortname", "version", "description", "url"):
        limit = 63 if key in ("description", "url") else 31
        if not meta[key].strip() or len(meta[key]) > limit:
            raise ValueError(f"Keep {key} in core.json within 1–{limit} characters")
    if CORE.name != f"{meta['author']}.{meta['shortname']}" or not re.fullmatch(
        r"\d+\.\d+\.\d+", version
    ):
        raise ValueError("Check author, shortname and version in core.json")
    url = urlsplit(meta["url"])
    if url.scheme not in ("http", "https") or not url.hostname:
        raise ValueError("Check the project URL in core.json")
    released = date.fromisoformat(meta["date_release"])
    if released.isoformat() != meta["date_release"]:
        raise ValueError("Use YYYY-MM-DD for date_release in core.json")
    return Path("build/release") / f"{CORE.name}_{version}_{released}.zip"


def build(project, prepare, compile_core):
    fit = project / "output_files"
    # Invalidate just this candidate before any stage can fail.
    destination().unlink(missing_ok=True)
    stamp = fit / "fit.json"
    stamp.unlink(missing_ok=True)
    source = sources()
    prepare()
    design = generated(project)
    # Require fresh reports and a fresh RBF even after an interrupted build.
    for path in output_files(fit):
        path.unlink(missing_ok=True)
    compile_core()
    check_fit(fit)
    if source != sources() or design != generated(project):
        raise ValueError("Hardware inputs changed during compilation. Rebuild with make")
    record = {"source": source, "project": design, "products": hashes(fit, output_files(fit))}
    stamp.write_text(json.dumps(record, indent=2, sort_keys=True) + "\n")
    package(fit)


def check_fit(fit):
    report = (fit / "ap_core.map.rpt").read_text(errors="replace")
    roms = set(re.findall(r"^; (\w+\.hex)\s*; yes\s*;", report, re.MULTILINE))
    required = set()
    for source in Path("rtl").glob("*.sv"):
        required.update(re.findall(r'\$readmem[hb]\("([^"]+)"', source.read_text()))
    if "(127005)" in report or not required or required - roms:
        raise ValueError(f"Check ROM initialization in ap_core.map.rpt. Missing {required - roms}")

    summary = (fit / "ap_core.sta.summary").read_text()
    slacks = re.findall(r"^Slack\s*:\s*([-\d.]+)", summary, re.MULTILINE)
    if not slacks:
        raise ValueError("Missing timing analysis")
    if min(map(float, slacks)) < 0:
        raise ValueError(f"Timing violation. See {fit / 'ap_core.sta.summary'}")
    sta = (fit / "ap_core.sta.rpt").read_text(errors="replace")
    if "(332148)" in sta:
        raise ValueError("Quartus reported unmet timing requirements")
    if not re.search(r"; Unconstrained Clocks\s*; 0\s*; 0\s*;", sta):
        raise ValueError("Missing or unconstrained clocks")
    if re.search(r"^; dram_.*; No (input|output) delay", sta, re.MULTILINE):
        raise ValueError("Missing SDRAM pin delays")
    for check in ("setup", "hold"):
        if f"{check.title()} 'clk_74a'" not in summary:
            raise ValueError(f"Missing system clock {check} results")
        check_memory(fit, check)


def check_memory(fit, check):
    # The upper address bits and dram_ba[0] are constant in this design.
    dq = {f"dram_dq[{i}]" for i in range(16)}
    outputs = (
        dq
        | {f"dram_a[{i}]" for i in range(11)}
        | {
            "dram_clk",
            "dram_cke",
            "dram_ba[1]",
            "dram_dqm[0]",
            "dram_dqm[1]",
            "dram_we_n",
            "dram_ras_n",
            "dram_cas_n",
        }
    )
    for direction in ("in", "out"):
        path = fit / f"mem_{direction}_{check}.rpt"
        report = path.read_text()
        result = re.search(
            rf"Found [1-9]\d* {check} paths \(0 violated\).*slack is ([-.0-9]+)", report
        )
        if not result or float(result[1]) < 0:
            raise ValueError(f"Missing or failing paths in {path}")
        paths = re.findall(
            r"^;\s*([\d.-]+)\s*;\s*(\S+)\s*;\s*(\S+)\s*;\s*clk_74a\s*;", report, re.MULTILINE
        )
        if any(float(slack) < 0 for slack, _, _ in paths):
            raise ValueError(f"Negative slack in {path}")
        if direction == "in":
            missing = dq - {src for _, src, dst in paths if "|result[" in dst}
        else:
            missing = outputs - {dst for _, _, dst in paths}
            missing |= dq - {dst for _, src, dst in paths if "|oe" in src}
            missing |= dq - {dst for _, src, dst in paths if "|dout[" in src}
        if missing:
            raise ValueError(f"{path} lacks coverage of {sorted(missing)}")


def menu_image(path, width, height, *, monochrome=False):
    data = path.read_bytes()
    # Pocket stores each sample as a brightness byte followed by zero.
    if len(data) != width * height * 2 or any(data[1::2]):
        raise ValueError(f"Invalid {width} × {height} Pocket image in {path}")
    shades = set(data[::2])
    if len(shades) < 2 or (monochrome and shades != {0, 255}):
        raise ValueError(f"Invalid palette in {path}")
    return data


def package(fit):
    output = destination()
    stamp = fit / "fit.json"
    if not stamp.is_file():
        raise ValueError("Missing fit record. Build the hardware with make")
    record = json.loads(stamp.read_text())
    if (
        record["source"] != sources()
        or record["project"] != generated(fit.parent)
        or record["products"] != hashes(fit, output_files(fit))
    ):
        raise ValueError("Stale or modified fit. Rebuild with make")
    check_fit(fit)
    # Allowlist the release files so local files can never enter the archive.
    files = {}
    for name in ("core", "audio", "data", "input", "interact", "variants", "video"):
        path = CORE / f"{name}.json"
        files[path] = path.read_bytes()
        if json.loads(files[path])[name]["magic"] != "APF_VER_1":
            raise ValueError(f"Invalid {path}")
    updaters = CORE / "updaters.json"
    files[updaters] = updaters.read_bytes()
    manifest = json.loads(files[updaters])
    tools = manifest.get("declare_ai") if isinstance(manifest, dict) else None
    if not isinstance(tools, list) or not tools or any(
        not isinstance(tool, str) or not tool.strip() for tool in tools
    ):
        raise ValueError("List the tools used in updaters.json")
    mappings = json.loads(files[CORE / "input.json"])["input"]["controllers"][0]["mappings"]
    if not 1 <= len(mappings) <= 8 or any(not 1 <= len(m["name"]) <= 19 for m in mappings):
        raise ValueError("Pocket supports 1–8 controls with 1–19 characters per label")
    if any(len({m[field] for m in mappings}) != len(mappings) for field in ("key", "id")):
        raise ValueError("Duplicate button or ID in input.json")
    core = json.loads(files[CORE / "core.json"])["core"]
    meta = core["metadata"]
    platform = Path("pocket/Platforms/pocketmatter.json")
    files[platform] = platform.read_bytes()
    if (
        meta["platform_ids"] != [platform.stem]
        or not json.loads(files[platform])["platform"]["name"]
    ):
        raise ValueError("Invalid platform metadata")
    info = (CORE / "info.txt").read_bytes()
    lines = info.decode("ascii").splitlines()
    if not 1 <= len(lines) <= 32 or any(len(line) > 32 for line in lines):
        raise ValueError("Keep info.txt within the 32 × 32 help screen")
    files[CORE / "info.txt"] = info
    icon = CORE / "icon.bin"
    art = platform.parent / "_images" / f"{platform.stem}.bin"
    files[icon] = menu_image(icon, 36, 36, monochrome=True)
    files[art] = menu_image(art, 521, 165)

    rbf = (fit / "ap_core.rbf").read_bytes()
    if not rbf or core["cores"][0]["filename"] != "bitstream.rbf_r":
        raise ValueError("Missing or mismatched bitstream")
    files[CORE / "bitstream.rbf_r"] = rbf.translate(REVERSE)
    output.parent.mkdir(parents=True, exist_ok=True)
    pending = output.with_suffix(".tmp")
    with ZipFile(pending, "w") as archive:
        # Updaters expect this directory even though the core needs no assets.
        common = ZipInfo(f"Assets/{platform.stem}/common/")
        common.external_attr = (0o40755 << 16) | 0x10
        archive.writestr(common, b"")
        for path, data in sorted(files.items()):
            name = path.relative_to("pocket").as_posix()
            archive.writestr(ZipInfo(name), data, compress_type=ZIP_DEFLATED)
    with ZipFile(pending) as archive:
        if archive.testzip() is not None:
            raise ValueError("Failed ZIP integrity check")
    pending.replace(output)
    print(hashlib.sha256(output.read_bytes()).hexdigest(), output)


if __name__ == "__main__":
    package(Path(sys.argv[1]))
