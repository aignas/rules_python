---
trigger: model_decision
description: Choosing versions when bumping dependencies and tools
---

# Version Bumps

* When bumping a dependency or tool version (e.g. `bazel_binaries`), pick the
  newest patch release of the chosen minor version, which carries the latest
  security fixes. Use exact versions only when the owner specifies them.
