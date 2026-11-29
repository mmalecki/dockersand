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

# The commands an app's image runs, by app
function "commands" {
  params = [app]
  result = lookup({
    "all-agents" = ["claude", "codex", "opencode", "pi"]
  }, app, [app])
}

# Runs each image's commands, so that one npm installed broken, such as with
# an optional dependency it couldn't fetch, fails the run instead of getting
# published. Not in the default group, and what they build isn't kept.
target "checks" {
  name = base == "agents" ? "check-${app}" : "check-${app}-chromium"
  matrix = {
    app = ["bash", "claude", "codex", "opencode", "pi", "all-agents"]
    base = ["agents", "agents-chromium"]
  }
  dockerfile-inline = <<-EOT
    FROM image
    RUN ${join(" && ", formatlist("%s --version", concat(commands(app), base == "agents" ? [] : ["chromium"])))}
  EOT
  contexts = {
    image = base == "agents" ? "target:${app}" : "target:${app}-chromium"
  }
  output = ["type=cacheonly"]
}
