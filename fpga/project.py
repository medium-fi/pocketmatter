"""Integrate pocketmatter into a pinned Analogue core template."""

import re
import shutil
import subprocess
import sys
from pathlib import Path

TEMPLATE = "https://github.com/open-fpga/core-template.git"
REVISION = "da3a021b1eaf742604d86d8dc9b33a6666263e6a"
PROJECT = Path("build/project")


def framework():
    # Keep the dependency out of the release tree. Never import the demo RBF.
    cache = Path("build/template.git")
    git = ["git", "-C", cache]
    if not cache.exists():
        subprocess.run(["git", "init", "-q", "--bare", cache], check=True)
    if subprocess.call([*git, "cat-file", "-e", REVISION], stderr=subprocess.DEVNULL):
        subprocess.run([*git, "fetch", "-q", "--depth=1", TEMPLATE, REVISION], check=True)
    archive = subprocess.check_output(
        [*git, "archive", REVISION + ":src/fpga", "ap_core.qpf", "ap_core.qsf", "apf", "core"]
    )
    subprocess.run(["tar", "-xf", "-"], input=archive, cwd=PROJECT, check=True)


def connect():
    top = PROJECT / "core/core_top.v"
    code = top.read_text()
    # Replace the template's SDRAM tie-offs and demo video/audio generator.
    code = code[: code.index("assign dram_a =")] + code[code.index("assign sram_a =") :]
    prefix = code[: code.index("// video generation")]
    pll = code[code.index("    wire    clk_core_12288;") :]
    top.write_text(prefix + Path("fpga/instance.vh").read_text() + "\n" + pll)

    sdc = PROJECT / "core/core_constraints.sdc"
    sdc.write_text(Path("fpga/mobile.sdc").read_text() + "\n" + sdc.read_text())


def configure():
    qsf = PROJECT / "ap_core.qsf"
    settings = qsf.read_text().replace('FITTER_EFFORT "AUTO FIT"', 'FITTER_EFFORT "STANDARD FIT"')
    settings = settings.replace("set_global_assignment -name ENABLE_SIGNALTAP ON\n", "")
    # APF already sources this file. Apply the pin delays exactly once.
    settings = settings.replace(
        "set_global_assignment -name SDC_FILE core/core_constraints.sdc", ""
    )
    settings = re.sub(
        r"(PHYSICAL_SYNTHESIS_\w+|ECO_OPTIMIZE_TIMING|PRE_MAPPING_RESYNTHESIS) ON",
        r"\1 OFF",
        settings,
    )
    settings += """
set_global_assignment -name SEED 3

set_global_assignment -name ENABLE_SIGNALTAP OFF
set_global_assignment -name AUTO_SHIFT_REGISTER_RECOGNITION OFF
"""
    for source in sorted(Path("rtl").glob("*.sv")):
        shutil.copyfile(source, PROJECT / source.name)
        settings += f"set_global_assignment -name SYSTEMVERILOG_FILE {source.name}\n"
    settings += """
set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to dram_*
set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to dram_dq[*]
set_global_assignment -name NUM_PARALLEL_PROCESSORS 4
"""
    qsf.write_text(settings)


def prepare():
    PROJECT.mkdir(parents=True, exist_ok=True)
    framework()
    connect()
    configure()
    subprocess.run([sys.executable, "../../fpga/tables.py"], cwd=PROJECT, check=True)


def compile_core():
    # This fit is sensitive to parallelism. Use one worker for mapping.
    def run(*args):
        subprocess.run(args, cwd=PROJECT, check=True)

    qsf = PROJECT / "ap_core.qsf"
    settings = qsf.read_text()
    if settings.count("NUM_PARALLEL_PROCESSORS 4") != 1:
        raise ValueError("Unexpected Quartus worker settings")
    qsf.write_text(settings.replace("NUM_PARALLEL_PROCESSORS 4", "NUM_PARALLEL_PROCESSORS 1"))
    try:
        run("quartus_sh", "-t", "apf/build_id_gen.tcl", "compile", "ap_core", "ap_core")
        run("quartus_map", "ap_core")
    finally:
        qsf.write_text(settings)
    for tool in ("quartus_fit", "quartus_asm", "quartus_sta"):
        run(tool, "ap_core")
    run("quartus_sta", "-t", "../../fpga/timing.tcl")


if __name__ == "__main__":
    if sys.argv[1:] == ["--build"]:
        from package import build

        build(PROJECT, prepare, compile_core)
    else:
        prepare()
