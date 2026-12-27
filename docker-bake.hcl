# Builds `agents`, its variants, and each app on each of those bases.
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
  targets = ["agents", "variants", "apps"]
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

# Extra bases, the tools they add, and the toolsets to check in each app.
function "variants" {
  params = []
  result = {
    agents-browsers = { parent = "agents", recipe = "browsers", toolsets = ["browsers"] }
    agents-hardware = { parent = "agents", recipe = "hardware", toolsets = ["hardware"] }
    agents-full = { parent = "agents-hardware", recipe = "browsers", toolsets = ["browsers", "hardware"] }
  }
}

function "variant_checks" {
  params = [base]
  result = base == "agents" ? [] : [
    for tools in variants()[base].toolsets : {
      browsers = "chromium --version && firefox-esr --version"
      hardware = "cad --version && kicad-cli version && ngspice --version"
    }[tools]
  ]
}

target "variants" {
  name = base
  matrix = {
    base = keys(variants())
  }
  inherits = ["image"]
  dockerfile = "dockerfiles/Dockerfile.${variants()[base].recipe}"
  args = {
    BASE = variants()[base].parent
  }
  contexts = {
    (variants()[base].parent) = "target:${variants()[base].parent}"
  }
  tags = [tag(base)]
}

# Not a variable, which the environment could change
function "apps" {
  params = []
  result = ["bash", "claude", "codex", "opencode", "pi"]
}

function "bases" {
  params = []
  result = concat(["agents"], keys(variants()))
}

# Use the base's suffix, e.g. claude-hardware on agents-hardware.
function "app_image" {
  params = [app, base]
  result = replace(base, "agents", app)
}

target "apps" {
  name = app_image(app, base)
  matrix = {
    app = apps()
    base = bases()
  }
  inherits = ["image"]
  dockerfile = "dockerfiles/Dockerfile.${app}"
  args = {
    BASE = base
  }
  contexts = {
    (base) = "target:${base}"
  }
  tags = [tag(app_image(app, base))]
}

# Runs each image's app, so that one npm installed broken, such as with
# an optional dependency it couldn't fetch, fails the run instead of getting
# published. Not in the default group, and what they build isn't kept.
target "checks" {
  name = "check-${app_image(app, base)}"
  matrix = {
    app = apps()
    base = bases()
  }
  dockerfile-inline = <<-EOT
    FROM image
    RUN ${join(" && ", concat(["${app} --version"], variant_checks(base)))}
  EOT
  contexts = {
    image = "target:${app_image(app, base)}"
  }
  output = ["type=cacheonly"]
}
