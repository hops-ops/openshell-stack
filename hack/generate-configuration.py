#!/usr/bin/env python3
"""Generate configuration.yaml from upbound.yaml for local schema validation."""

import sys
from pathlib import Path

try:
    import yaml
except Exception:
    import subprocess

    subprocess.check_call(
        [sys.executable, "-m", "pip", "install", "--quiet", "--user", "PyYAML"]
    )
    import yaml

out_file = Path(sys.argv[1])
project = yaml.safe_load(Path("upbound.yaml").read_text())
spec = project.get("spec") or {}
depends_on = []
for dep in spec.get("dependsOn") or []:
    kind = str(dep.get("kind", "")).strip().lower()
    package = dep.get("package")
    version = dep.get("version")
    if not package:
        continue
    if kind == "provider":
        item = {"provider": package}
    elif kind == "function":
        item = {"function": package}
    elif kind == "configuration":
        item = {"configuration": package}
    else:
        continue
    if version is not None:
        item["version"] = version
    depends_on.append(item)

output = {
    "apiVersion": "meta.pkg.crossplane.io/v1alpha1",
    "kind": "Configuration",
    "metadata": {"name": project["metadata"]["name"]},
    "spec": {"dependsOn": depends_on},
}
out_file.write_text(yaml.safe_dump(output, sort_keys=False))
