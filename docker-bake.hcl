# Builds every image in dockerfiles/: `agents`, `agents-chromium` on it, and
# each app twice, as <app> on `agents` and <app>-chromium on `agents-chromium`.
# Each image builds on its base from the same run, never on a stale copy.

# Tags the images go under, before their names: empty for bare names, such as
# `claude`, or a registry path, such as ghcr.io/mmalecki/dockersand
variable "REGISTRY" {
  default = ""
}

# Links the images to their source, as the ghcr.io packages' repository
variable "SOURCE" {
  default = ""
}

variable "REVISION" {
  default = ""
}

function "tag" {
  params = [name]
  result = REGISTRY == "" ? name : lower("${REGISTRY}/${name}")
}

group "default" {
  targets = ["agents", "agents-chromium", "apps"]
}

target "image" {
  context = "."
  labels = {
    "org.opencontainers.image.source" = SOURCE == "" ? null : SOURCE
    "org.opencontainers.image.revision" = REVISION == "" ? null : REVISION
  }
}

target "agents" {
  inherits = ["image"]
  dockerfile = "dockerfiles/Dockerfile.agents"
  tags = [tag("agents")]
}

target "agents-chromium" {
  inherits = ["image"]
  dockerfile = "dockerfiles/Dockerfile.chromium"
  contexts = {
    agents = "target:agents"
  }
  tags = [tag("agents-chromium")]
}

target "apps" {
  name = base == "agents" ? app : "${app}-chromium"
  matrix = {
    app = ["bash", "claude", "codex", "opencode", "pi", "all-agents"]
    base = ["agents", "agents-chromium"]
  }
  inherits = ["image"]
  dockerfile = "dockerfiles/Dockerfile.${app}"
  args = {
    BASE = base
  }
  contexts = {
    (base) = "target:${base}"
  }
  tags = [tag(base == "agents" ? app : "${app}-chromium")]
}
