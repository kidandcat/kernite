import os
import subprocess
from pathlib import Path

Import("env")

proj_dir = Path(env["PROJECT_DIR"]).resolve()
kern_root = (proj_dir / "../../..").resolve()
kern_bin = os.environ.get("KERNC") or str(kern_root / "build/kern")
kn_src = proj_dir / "rp2040_app.kn"
gen_dir = Path(env["PROJECT_BUILD_DIR"]) / env["PIOENV"] / "kernite_gen"
gen_dir.mkdir(parents=True, exist_ok=True)
gen_c = gen_dir / "rp2040_app_kn.c"

if not os.path.exists(kern_bin):
    raise RuntimeError(
        f"Kernite compiler not found at {kern_bin}. Run ./bootstrap.sh at repo root first."
    )

print(f"[kernite] {kn_src.name} -> {gen_c}")
subprocess.run(
    [kern_bin, "build", "--emit-c", str(kn_src), "-o", str(gen_c)],
    check=True,
)
