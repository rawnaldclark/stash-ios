"""Leaves only some tests in a build's .xctestrun: only_tests.py <file.xctestrun> <new file.xctestrun> <Class/test>..."""
import plistlib
import sys

path, new, *tests = sys.argv[1:]
with open(path, "rb") as file:
    run = plistlib.load(file)
# Xcode's older form has the targets at the top, its newer one in configurations.
targets = [t for c in run.get("TestConfigurations", []) for t in c["TestTargets"]] or [v for k, v in run.items() if isinstance(v, dict) and "TestBundlePath" in v]
assert targets, "no test target in " + path
for target in targets:
    target["OnlyTestIdentifiers"] = tests
with open(new, "wb") as file:
    plistlib.dump(run, file)
print(new, "has", len(targets), "target with only", ", ".join(tests))
